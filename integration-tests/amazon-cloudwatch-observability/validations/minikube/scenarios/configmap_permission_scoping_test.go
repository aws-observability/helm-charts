// Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
// SPDX-License-Identifier: Apache-2.0

package scenarios

import (
	"context"
	"testing"

	"github.com/aws-observability/helm-charts/integration-tests/amazon-cloudwatch-observability/util"
	"github.com/aws-observability/helm-charts/integration-tests/amazon-cloudwatch-observability/validations/minikube"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	authorizationV1 "k8s.io/api/authorization/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

const agentName = "cloudwatch-agent"

func TestConfigMapPermissionScoping(t *testing.T) {
	k8sClient, err := util.NewK8sClient()
	require.NoError(t, err)

	t.Run("ClusterRoleHasNoConfigMapAccess", func(t *testing.T) {
		clusterRole, err := k8sClient.GetClusterRole(agentName + "-role")
		require.NoError(t, err)

		for _, rule := range clusterRole.Rules {
			assert.NotContains(t, rule.Resources, "configmaps",
				"ClusterRole should not grant any configmaps access")
		}
	})

	t.Run("NamespaceScopedRoleExists", func(t *testing.T) {
		role, err := k8sClient.GetRole(minikube.Namespace, agentName+"-role")
		require.NoError(t, err)
		require.Len(t, role.Rules, 3, "Role should have exactly three rules")

		assert.Equal(t, []string{""}, role.Rules[0].APIGroups)
		assert.Equal(t, []string{"configmaps"}, role.Rules[0].Resources)
		assert.Equal(t, []string{"get", "update"}, role.Rules[0].Verbs)
		assert.Equal(t, []string{"cwagent-clusterleader", "otel-container-insight-clusterleader"}, role.Rules[0].ResourceNames)

		assert.Equal(t, []string{""}, role.Rules[1].APIGroups)
		assert.Equal(t, []string{"configmaps"}, role.Rules[1].Resources)
		assert.Equal(t, []string{"create"}, role.Rules[1].Verbs)
		assert.Empty(t, role.Rules[1].ResourceNames)

		assert.Equal(t, []string{"coordination.k8s.io"}, role.Rules[2].APIGroups)
		assert.Equal(t, []string{"leases"}, role.Rules[2].Resources)
		assert.Equal(t, []string{"get", "list", "watch", "create", "update", "delete"}, role.Rules[2].Verbs)
	})

	t.Run("NamespaceScopedRoleBindingExists", func(t *testing.T) {
		roleBindings, err := k8sClient.ListRoleBindings(minikube.Namespace)
		require.NoError(t, err)

		var found bool
		for _, rb := range roleBindings.Items {
			if rb.Name != agentName+"-role-binding" {
				continue
			}
			found = true
			assert.Equal(t, "Role", rb.RoleRef.Kind)
			assert.Equal(t, agentName+"-role", rb.RoleRef.Name)
			require.Len(t, rb.Subjects, 1)
			assert.Equal(t, "ServiceAccount", rb.Subjects[0].Kind)
			assert.Equal(t, agentName, rb.Subjects[0].Name)
			assert.Equal(t, minikube.Namespace, rb.Subjects[0].Namespace)
		}
		assert.True(t, found, "RoleBinding %s-role-binding not found in namespace %s", agentName, minikube.Namespace)
	})

	t.Run("ServiceAccountAccess", func(t *testing.T) {
		sa := "system:serviceaccount:" + minikube.Namespace + ":" + agentName
		cases := []struct {
			verb, resource, subresource, namespace, name string
			allowed                                      bool
		}{
			{"get", "configmaps", "", "kube-system", "aws-auth", false},
			{"get", "configmaps", "", "default", "", false},
			{"list", "configmaps", "", minikube.Namespace, "", false},
			{"get", "configmaps", "", minikube.Namespace, "fluent-bit-config", false},
			{"update", "configmaps", "", minikube.Namespace, "fluent-bit-config", false},
			{"get", "configmaps", "", minikube.Namespace, "cwagent-clusterleader", true},
			{"update", "configmaps", "", minikube.Namespace, "cwagent-clusterleader", true},
			{"get", "configmaps", "", minikube.Namespace, "otel-container-insight-clusterleader", true},
			{"update", "configmaps", "", minikube.Namespace, "otel-container-insight-clusterleader", true},
			{"create", "configmaps", "", minikube.Namespace, "", true},
			{"get", "nodes", "proxy", "", "", true},
		}
		for _, c := range cases {
			review := &authorizationV1.SubjectAccessReview{
				Spec: authorizationV1.SubjectAccessReviewSpec{
					User: sa,
					ResourceAttributes: &authorizationV1.ResourceAttributes{
						Verb:        c.verb,
						Resource:    c.resource,
						Subresource: c.subresource,
						Namespace:   c.namespace,
						Name:        c.name,
					},
				},
			}
			result, err := k8sClient.Clientset().AuthorizationV1().SubjectAccessReviews().
				Create(context.Background(), review, metav1.CreateOptions{})
			require.NoError(t, err)
			assert.Equal(t, c.allowed, result.Status.Allowed,
				"%s %s/%s name=%q namespace=%q", c.verb, c.resource, c.subresource, c.name, c.namespace)
		}
	})

	t.Log("ConfigMap permission scoping validation passed")
}
