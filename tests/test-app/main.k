import models.io.crossplane.helmm.v1beta1 as helmv1beta1
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1
import models.io.upbound.platform.v1alpha1 as platformv1alpha1

_xrUid = "3cf5e489-1512-5078-b575-3aeae0f79c88"

_items = [
    metav1alpha1.CompositionTest{
        metadata.name: "app"
        spec= {
            assertResources: [
                platformv1alpha1.App{
                    metadata = {
                        name = "configuration-app"
                        namespace = "default"
                        labels = {
                            "platform.upbound.io/deletion-ordering" = "enabled"
                            "test-label" = "test-value"
                        }
                    }
                    spec = {
                        parameters = {
                            helm = {
                                wait = False
                            }
                            passwordSecretRef = {
                                name = "configuration-app-mariadb"
                                namespace = "default"
                            }
                            providerConfigName = "uptest"
                        }
                    }
                }
                helmv1beta1.Release{
                    metadata = {
                        annotations = {
                            "crossplane.io/composition-resource-name" = "helmRelease"
                        }
                        labels = {
                            "platform.upbound.io/deletion-ordering" = "enabled"
                            "test-label" = "test-value"
                        }
                        ownerReferences = [
                            {
                                apiVersion = "platform.upbound.io/v1alpha1"
                                blockOwnerDeletion = True
                                controller = True
                                kind = "App"
                                name = "configuration-app"
                                uid = _xrUid
                            }
                        ]
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider = {
                            chart = {
                                name = "ghost"
                                repository = "oci://registry-1.docker.io/bitnamicharts"
                                version = "25.0.4"
                            }
                            namespace = "ghost"
                            set = [
                                {
                                    name = "externalDatabase.host"
                                    valueFrom = {
                                        secretKeyRef = {
                                            key = "host"
                                            name = "configuration-app-mariadb"
                                        }
                                    }
                                }
                                {
                                    name = "externalDatabase.user"
                                    valueFrom = {
                                        secretKeyRef = {
                                            key = "username"
                                            name = "configuration-app-mariadb"
                                        }
                                    }
                                }
                                {
                                    name = "externalDatabase.password"
                                    valueFrom = {
                                        secretKeyRef = {
                                            key = "password"
                                            name = "configuration-app-mariadb"
                                        }
                                    }
                                }
                            ]
                            values = {
                                image = {
                                    registry = "docker.io"
                                    repository = "bitnamilegacy/ghost"
                                    tag = "6.0.5-debian-12-r0"
                                    debug = True
                                }
                                volumePermissions = {
                                    enabled = True
                                    image = {
                                        registry = "docker.io"
                                        repository = "bitnamilegacy/os-shell"
                                        tag = "12-debian-12-r51"
                                    }
                                }
                                service = {
                                    type = "LoadBalancer"
                                }
                                persistence = {
                                    size = "10Gi"
                                }
                                mysql = {
                                    enabled = False
                                }
                                externalDatabase = {
                                    port = 3306
                                    database = "upbound"
                                    ssl = True
                                }
                                extraEnvVars = [
                                    {
                                        name = "database__connection__ssl__rejectUnauthorized"
                                        value = "false"
                                    }
                                ]
                                ghostBlogTitle = "Upbound Rocks!"
                                ghostHost = "upboundrocks.cloud"
                            }
                            wait = False
                        }
                        providerConfigRef = {
                            kind = "ProviderConfig"
                            name = "uptest"
                        }
                        rollbackLimit = 3
                    }
                }
            ]
            compositionPath: "apis/apps/composition.yaml"
            xrPath: "examples/app/app-xr.yaml"
            xrdPath: "apis/apps/definition.yaml"
            timeoutSeconds: 60
            validate: False
        }
    }
]

# Teardown gates: once the Release is observed, an observe-only Object on the
# chart's Service (fullname <release>-<chart>) waits for its load balancer on delete.
_observedRelease = lambda name: str -> any {
    helmv1beta1.Release{
        metadata = {
            name = name
            namespace = "default"
            annotations = {
                "crossplane.io/composition-resource-name" = "helmRelease"
                "crossplane.io/external-name" = name
            }
        }
        spec.forProvider.chart.name = "ghost"
    }
}
_observedGate = lambda resName: str, name: str -> any {
    {
        apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
        kind = "Object"
        metadata = {
            name = name
            namespace = "default"
            annotations = {"crossplane.io/composition-resource-name" = resName}
        }
        spec.forProvider.manifest = {}
    }
}
# Parameters aren't named like the keys: KCL would put their values in those keys.
_gate = lambda resName: str, policies: [str], objApiVersion: str, objKind: str, objName: str -> any {
    {
        apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
        kind = "Object"
        metadata.annotations = {"crossplane.io/composition-resource-name" = resName}
        spec = {
            managementPolicies = policies
            forProvider.manifest = {
                apiVersion = objApiVersion
                kind = objKind
                metadata = {
                    name = objName
                    namespace = "ghost"
                }
            }
            providerConfigRef = {
                kind = "ProviderConfig"
                name = "uptest"
            }
        }
    }
}
_usage = lambda resName: str, objKind: str, release: str, gate: str -> any {
    {
        apiVersion = "protection.crossplane.io/v1beta1"
        kind = "Usage"
        metadata.annotations = {"crossplane.io/composition-resource-name" = resName}
        spec = {
            replayDeletion = True
            reason = "The Release must outlive its {} until the load balancer is deleted".format(objKind)
            "of" = {
                apiVersion = "helm.m.crossplane.io/v1beta1"
                kind = "Release"
                resourceRef.name = release
            }
            "by" = {
                apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                kind = "Object"
                resourceRef.name = gate
            }
        }
    }
}

_items += [
    metav1alpha1.CompositionTest{
        metadata.name: "app-teardown-gate-service"
        spec= {
            observedResources: [_observedRelease("configuration-app-6bcc0e315135")]
            assertResources: [
                _gate("serviceGate", ["Observe", "Delete"], "v1", "Service", "configuration-app-6bcc0e315135-ghost")
            ]
            compositionPath: "apis/apps/composition.yaml"
            xrPath: "examples/app/app-xr.yaml"
            xrdPath: "apis/apps/definition.yaml"
            timeoutSeconds: 60
            validate: False
        }
    }
    # Ingress enabled, a release name that contains the chart name (fullname =
    # release name), gates observed: the Release outlives both. Created gates
    # stay without the label or a LoadBalancer (dropping one would delete the
    # object), and an XR that may not delete gets observe-only gates. The App's
    # service values win over the LoadBalancer default.
    metav1alpha1.CompositionTest{
        metadata.name: "app-teardown-gates-ingress"
        spec= {
            xr = platformv1alpha1.App{
                metadata = {
                    name = "blog-ghost"
                    namespace = "default"
                }
                spec.parameters = {
                    managementPolicies = ["Create", "Observe", "Update", "LateInitialize"]
                    helm = {
                        chart = {
                            name = "ghost"
                            repo = "oci://registry-1.docker.io/bitnamicharts"
                        }
                        values = {
                            ingress.enabled = True
                            service = {
                                type = "ClusterIP"
                                annotations = {"example.com/a" = "b"}
                            }
                        }
                        wait = False
                    }
                    passwordSecretRef = {
                        name = "blog-mariadb"
                        namespace = "default"
                    }
                    providerConfigName = "uptest"
                }
            }
            observedResources: [
                _observedRelease("blog-ghost-3e6b06a0b502")
                _observedGate("serviceGate", "blog-ghost-1a2b3c4d5e6f")
                _observedGate("ingressGate", "blog-ghost-6f5e4d3c2b1a")
            ]
            assertResources: [
                _gate("serviceGate", ["Observe"], "v1", "Service", "blog-ghost-3e6b06a0b502")
                _gate("ingressGate", ["Observe"], "networking.k8s.io/v1", "Ingress", "blog-ghost-3e6b06a0b502")
                _usage("usageReleaseByServiceGate", "Service", "blog-ghost-3e6b06a0b502", "blog-ghost-1a2b3c4d5e6f")
                _usage("usageReleaseByIngressGate", "Ingress", "blog-ghost-3e6b06a0b502", "blog-ghost-6f5e4d3c2b1a")
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.annotations = {"crossplane.io/composition-resource-name" = "helmRelease"}
                    spec.forProvider.values.service = {
                        type = "ClusterIP"
                        annotations = {"example.com/a" = "b"}
                    }
                }
            ]
            compositionPath: "apis/apps/composition.yaml"
            xrdPath: "apis/apps/definition.yaml"
            timeoutSeconds: 60
            validate: False
        }
    }
]
items= _items
