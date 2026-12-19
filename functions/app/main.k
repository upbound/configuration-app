import models.io.upbound.platform.v1alpha1 as platformv1alpha1
import models.io.crossplane.helmm.v1beta1 as helmv1beta1
import models.io.crossplane.kubernetesm.v1alpha1 as k8sv1alpha1


oxr = option("params").oxr # observed composite resource
_ocds = option("params").ocds # observed composed resources
_dxr = option("params").dxr # desired composite resource
dcds = option("params").dcds # desired composed resources

params = oxr.spec.parameters

_metadata = lambda name: str -> any {
    { annotations = { "krm.kcl.dev/composition-resource-name" = name }}
}

# spec defaults
_defaults = {
    managementPolicies = params.managementPolicies or ["*"]
    providerConfigRef = {
        kind = "ProviderConfig"
        name = params.providerConfigName
    }
}

_namespace = "ghost"
_values = params.helm?.values or {}

_items = [
    helmv1beta1.Release {
        metadata = _metadata("helmRelease") | {
            labels = oxr.metadata.labels or {}
        }
        spec = _defaults | {
            forProvider = {
                chart = {
                    name = params.helm.chart.name
                    repository = params.helm.chart.repo
                    version = params.helm?.chart?.version or "25.0.4"
                }
                namespace = _namespace
                set = [
                    {
                        name = "externalDatabase.host"
                        valueFrom = {
                            secretKeyRef = {
                                key = "host"
                                name = params.passwordSecretRef.name
                            }
                        }
                    }
                    {
                        name = "externalDatabase.user"
                        valueFrom = {
                            secretKeyRef = {
                                key = "username"
                                name = params.passwordSecretRef.name
                            }
                        }
                    }
                    {
                        name = "externalDatabase.password"
                        valueFrom = {
                            secretKeyRef = {
                                key = "password"
                                name = params.passwordSecretRef.name
                            }
                        }
                    }
                ]
                values = params.helm.values | {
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
                    # A default: the App's own service values win.
                    service = (_values?.service or {}) | {type = _values?.service?.type or "LoadBalancer"}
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
                wait = params.helm.wait
            }
            rollbackLimit = 3
        }
    }
]
# Teardown gates (opt-in: label platform.upbound.io/deletion-ordering: enabled).
# The chart's LoadBalancer Service and Ingress own cloud load balancers and
# security groups, which their controller removes before it lets them go
# (finalizer). A gate only observes the object, but deleting the gate deletes it
# and waits until it is gone. It uses the cluster's kubernetes ProviderConfig, so
# a cluster that waits for its ProviderConfigs (configuration-aws-eks) outlives
# the load balancers. The Release outlives the gates, so whatever guards on the
# Release (e.g. the AWS Load Balancer Controller) does too.
_deletionOrdering = (oxr.metadata?.labels or {})?["platform.upbound.io/deletion-ordering"] == "enabled"
_releaseName = _ocds?["helmRelease"]?.Resource?.metadata?.annotations?["crossplane.io/external-name"]
# The chart's resource name: fullname as in `helm create` / Bitnami common.names.fullname.
_chartName = _values?.nameOverride or params.helm?.chart?.name or ""
_fullname = (_values?.fullnameOverride or (_releaseName if _chartName in _releaseName else "{}-{}".format(_releaseName, _chartName)))[:63] if _releaseName else ""
_fullname = _fullname[:-1] if _fullname.endswith("-") else _fullname
_policies = params.managementPolicies or ["*"]

_gates = [
    {name = "serviceGate", apiVersion = "v1", kind = "Service", wanted = (_values?.service?.type or "LoadBalancer") == "LoadBalancer"}
    {name = "ingressGate", apiVersion = "networking.k8s.io/v1", kind = "Ingress", wanted = bool(_values?.ingress?.enabled)}
]

_gateItems = [
    k8sv1alpha1.Object {
        metadata.annotations = {
            "krm.kcl.dev/composition-resource-name" = gate.name
            # Teardown only: the gate never holds up the App's readiness.
            "krm.kcl.dev/ready" = "True"
        }
        spec = {
            # Never changes the object; Delete only where the XR may delete.
            managementPolicies = ["Observe", "Delete"] if "*" in _policies or "Delete" in _policies else ["Observe"]
            forProvider.manifest = {
                apiVersion = gate.apiVersion
                kind = gate.kind
                metadata = {
                    name = _fullname
                    namespace = _namespace
                }
            }
            providerConfigRef = {
                kind = "ProviderConfig"
                name = params.providerConfigName
            }
        }
    }
    # Kept once created: dropping a gate would delete the live object.
    for gate in _gates if _fullname and ((_deletionOrdering and gate.wanted) or gate.name in _ocds)
]

# "of"/"by" quoted: KCL replaces an unquoted key with a variable of that name.
_usageItems = [
    {
        apiVersion = "protection.crossplane.io/v1beta1"
        kind = "Usage"
        metadata = _metadata("usageReleaseBy" + gate.name[0].upper() + gate.name[1:])
        spec = {
            replayDeletion = True
            reason = "The Release must outlive its {} until the load balancer is deleted".format(gate.kind)
            "of" = {
                apiVersion = "helm.m.crossplane.io/v1beta1"
                kind = "Release"
                resourceRef.name = _ocds["helmRelease"].Resource.metadata.name
            }
            "by" = {
                apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                kind = "Object"
                resourceRef.name = _ocds[gate.name].Resource.metadata.name
            }
        }
    }
    for gate in _gates if gate.name in _ocds and "helmRelease" in _ocds
]

items = _items + _gateItems + _usageItems
