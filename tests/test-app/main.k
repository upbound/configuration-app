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

# Teardown gate: once the Release is observed, an observe-only Object on the
# chart's Ingress (fullname, e.g. <release>-<chart>) waits for its load balancer.
_xr = lambda name: str, labels: {str:str}, policies: [str], values: {str:any} -> any {
    platformv1alpha1.App{
        metadata = {
            name = name
            namespace = "default"
            labels = labels
        }
        spec.parameters = {
            managementPolicies = policies
            helm = {
                chart = {
                    name = "ghost"
                    repo = "oci://registry-1.docker.io/bitnamicharts"
                }
                values = values
                wait = False
            }
            passwordSecretRef = {
                name = "{}-mariadb".format(name)
                namespace = "default"
            }
            providerConfigName = "uptest"
        }
    }
}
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
# Parameters aren't named like the keys: KCL would put their values in those keys.
_gate = lambda policies: [str], ingressName: str -> any {
    {
        apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
        kind = "Object"
        metadata.annotations = {"crossplane.io/composition-resource-name" = "ingressGate"}
        spec = {
            managementPolicies = policies
            forProvider.manifest = {
                apiVersion = "networking.k8s.io/v1"
                kind = "Ingress"
                metadata = {
                    name = ingressName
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
_spec = {
    compositionPath: "apis/apps/composition.yaml"
    xrdPath: "apis/apps/definition.yaml"
    timeoutSeconds: 60
    validate: False
}

_items += [
    metav1alpha1.CompositionTest{
        metadata.name: "app-teardown-gate"
        spec= _spec | {
            xr = _xr("configuration-app", {"platform.upbound.io/deletion-ordering" = "enabled"}, ["*"], {ingress.enabled = True})
            observedResources: [_observedRelease("configuration-app-6bcc0e315135")]
            assertResources: [
                _gate(["Observe", "Delete"], "configuration-app-6bcc0e315135-ghost")
            ]
        }
    }
    # A release name that contains the chart name (fullname = release name), the
    # gate observed: the Release outlives it. The gate stays without the label
    # (dropping it would delete the Ingress), and is observe-only for an XR that
    # may not delete. The App's service values win over the LoadBalancer default.
    metav1alpha1.CompositionTest{
        metadata.name: "app-teardown-gate-kept"
        spec= _spec | {
            xr = _xr("blog-ghost", {}, ["Create", "Observe", "Update", "LateInitialize"], {
                ingress.enabled = True
                service = {
                    type = "ClusterIP"
                    annotations = {"example.com/a" = "b"}
                }
            })
            observedResources: [
                _observedRelease("blog-ghost-3e6b06a0b502")
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "blog-ghost-6f5e4d3c2b1a"
                        namespace = "default"
                        annotations = {"crossplane.io/composition-resource-name" = "ingressGate"}
                    }
                    spec.forProvider.manifest = {}
                }
            ]
            assertResources: [
                _gate(["Observe"], "blog-ghost-3e6b06a0b502")
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata.annotations = {"crossplane.io/composition-resource-name" = "usageReleaseByIngressGate"}
                    spec = {
                        replayDeletion = True
                        reason = "The Release must outlive its Ingress until the load balancer is deleted"
                        "of" = {
                            apiVersion = "helm.m.crossplane.io/v1beta1"
                            kind = "Release"
                            resourceRef.name = "blog-ghost-3e6b06a0b502"
                        }
                        "by" = {
                            apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                            kind = "Object"
                            resourceRef.name = "blog-ghost-6f5e4d3c2b1a"
                        }
                    }
                }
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
        }
    }
]

# Volume gate: an observe-only Object reads the PVC's volume; the gate on that
# PV makes deleting the App wait until the CSI driver has deleted the volume.
_object = lambda resourceName: str, manifest: {str:any} -> any {
    {
        apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
        kind = "Object"
        metadata = {
            name = "configuration-app-{}".format(resourceName.lower())
            namespace = "default"
            annotations = {"crossplane.io/composition-resource-name" = resourceName}
        }
        spec.forProvider.manifest = manifest
        status.atProvider.manifest = manifest
    }
}
_volumeObject = lambda resourceName: str, policies: [str], manifest: {str:any} -> any {
    {
        apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
        kind = "Object"
        metadata.annotations = {"crossplane.io/composition-resource-name" = resourceName}
        spec = {
            managementPolicies = policies
            forProvider.manifest = manifest
            providerConfigRef = {
                kind = "ProviderConfig"
                name = "uptest"
            }
        }
    }
}
_pv = lambda pvName: str -> any {
    {
        apiVersion = "v1"
        kind = "PersistentVolume"
        metadata.name = pvName
    }
}

_items += [
    metav1alpha1.CompositionTest{
        metadata.name: "app-volume-gate"
        spec= _spec | {
            xr = _xr("configuration-app", {"platform.upbound.io/deletion-ordering" = "enabled"}, ["*"], {})
            observedResources: [
                _observedRelease("configuration-app-6bcc0e315135")
                _object("volumeClaim", {
                    apiVersion = "v1"
                    kind = "PersistentVolumeClaim"
                    metadata = {
                        name = "configuration-app-6bcc0e315135-ghost"
                        namespace = "ghost"
                    }
                    spec.volumeName = "pvc-0a1b2c3d"
                })
            ]
            assertResources: [
                _volumeObject("volumeClaim", ["Observe"], {
                    apiVersion = "v1"
                    kind = "PersistentVolumeClaim"
                    metadata = {
                        name = "configuration-app-6bcc0e315135-ghost"
                        namespace = "ghost"
                    }
                })
                _volumeObject("volumeGate", ["Observe", "Delete"], _pv("pvc-0a1b2c3d"))
            ]
        }
    }
    # The gate stays without the label (dropping it would delete the PV) and is
    # observe-only for an XR that may not delete.
    metav1alpha1.CompositionTest{
        metadata.name: "app-volume-gate-kept"
        spec= _spec | {
            xr = _xr("configuration-app", {}, ["Create", "Observe", "Update", "LateInitialize"], {})
            observedResources: [
                _observedRelease("configuration-app-6bcc0e315135")
                _object("volumeGate", _pv("pvc-0a1b2c3d"))
            ]
            assertResources: [
                _volumeObject("volumeGate", ["Observe"], _pv("pvc-0a1b2c3d"))
            ]
        }
    }
]
items= _items
