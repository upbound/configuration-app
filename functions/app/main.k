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
# Teardown gate (opt-in: label platform.upbound.io/deletion-ordering: enabled).
# An Ingress owns cloud load balancers and security groups (e.g. an ALB of the
# AWS Load Balancer Controller), which its controller removes before it lets
# the Ingress go (finalizer). Helm doesn't wait for that unless `wait` is set.
# The gate only observes the Ingress, but deleting the gate deletes it and waits
# until it is gone. It uses the cluster's kubernetes ProviderConfig, so a
# cluster that waits for its ProviderConfigs (configuration-aws-eks) outlives
# the load balancer, and a Usage keeps the Release until then, so whatever
# guards on the Release (e.g. the controller) does too.
_deletionOrdering = (oxr.metadata?.labels or {})?["platform.upbound.io/deletion-ordering"] == "enabled"
_releaseName = _ocds?["helmRelease"]?.Resource?.metadata?.annotations?["crossplane.io/external-name"]
# The chart's resource name: fullname as in `helm create` / Bitnami common.names.fullname.
_chartName = _values?.nameOverride or params.helm?.chart?.name or ""
_fullname = (_values?.fullnameOverride or (_releaseName if _chartName in _releaseName else "{}-{}".format(_releaseName, _chartName)))[:63] if _releaseName else ""
_fullname = _fullname[:-1] if _fullname.endswith("-") else _fullname
_policies = params.managementPolicies or ["*"]
# Kept once created: dropping the gate would delete the live Ingress.
_gated = _fullname and ((_deletionOrdering and _values?.ingress?.enabled) or "ingressGate" in _ocds)

_gateItems = [
    k8sv1alpha1.Object {
        metadata.annotations = {
            "krm.kcl.dev/composition-resource-name" = "ingressGate"
            # Teardown only: the gate never holds up the App's readiness.
            "krm.kcl.dev/ready" = "True"
        }
        spec = {
            # Never changes the Ingress; Delete only where the XR may delete.
            managementPolicies = ["Observe", "Delete"] if "*" in _policies or "Delete" in _policies else ["Observe"]
            forProvider.manifest = {
                apiVersion = "networking.k8s.io/v1"
                kind = "Ingress"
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
] if _gated else []

# "of"/"by" quoted: KCL replaces an unquoted key with a variable of that name.
_usageItems = [
    {
        apiVersion = "protection.crossplane.io/v1beta1"
        kind = "Usage"
        metadata = _metadata("usageReleaseByIngressGate")
        spec = {
            replayDeletion = True
            reason = "The Release must outlive its Ingress until the load balancer is deleted"
            "of" = {
                apiVersion = "helm.m.crossplane.io/v1beta1"
                kind = "Release"
                resourceRef.name = _ocds["helmRelease"].Resource.metadata.name
            }
            "by" = {
                apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                kind = "Object"
                resourceRef.name = _ocds["ingressGate"].Resource.metadata.name
            }
        }
    }
] if "ingressGate" in _ocds and "helmRelease" in _ocds else []

# Volume gate (same opt-in). helm uninstall deletes the chart's PVC, but the CSI
# driver deletes its volume only after the pod is gone and the volume detached;
# if the cluster goes first, the volume is left behind. An observe-only Object
# reads the PV's name from the PVC. Deleting the gate on the PV deletes it and
# waits until the driver has deleted the volume (reclaimPolicy Delete, honoured
# on PV deletion since Kubernetes 1.31), so the cluster's ProviderConfig stays
# in use until then. No Usage on the Release: the PV can't go before helm
# deletes the PVC. The CSI driver must outlive the gate too (its cluster's
# composition has to keep it while the ProviderConfig is in use).
_volumeName = _ocds?["volumeClaim"]?.Resource?.status?.atProvider?.manifest?.spec?.volumeName
# Kept once created, like the Ingress gate; follows the PVC to a new PV.
_pvName = _volumeName or _ocds?["volumeGate"]?.Resource?.spec?.forProvider?.manifest?.metadata?.name
_volumeItems = ([
    k8sv1alpha1.Object {
        metadata.annotations = {
            "krm.kcl.dev/composition-resource-name" = "volumeClaim"
            # The App is ready once the gate can be composed (the PVC is bound).
            "krm.kcl.dev/ready" = "True" if _volumeName else "False"
        }
        spec = {
            managementPolicies = ["Observe"]
            # Sees the binding without waiting for the next poll.
            watch = True
            forProvider.manifest = {
                apiVersion = "v1"
                kind = "PersistentVolumeClaim"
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
] if _fullname and _deletionOrdering else []) + ([
    k8sv1alpha1.Object {
        metadata.annotations = {
            "krm.kcl.dev/composition-resource-name" = "volumeGate"
            "krm.kcl.dev/ready" = "True"
        }
        spec = {
            managementPolicies = ["Observe", "Delete"] if "*" in _policies or "Delete" in _policies else ["Observe"]
            forProvider.manifest = {
                apiVersion = "v1"
                kind = "PersistentVolume"
                metadata.name = _pvName
            }
            providerConfigRef = {
                kind = "ProviderConfig"
                name = params.providerConfigName
            }
        }
    }
] if _pvName and (_deletionOrdering or "volumeGate" in _ocds) else [])

items = _items + _gateItems + _usageItems + _volumeItems
