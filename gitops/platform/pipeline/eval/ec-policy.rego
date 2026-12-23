# Conforma policy for the portal image (task verify-conforma), used by the portal release. Tests: opa test gitops/platform/pipeline/eval
# Conforma's built-in checks come first: the image signature and the attestation signatures verify against Tekton
# Chains' keyless identity (Trusted Artifact Signer certificate + Rekor), and the attestations are well formed.
# These rules add the release requirements. Conforma evaluates rules in single-name packages only.
package parasol

import rego.v1

# METADATA
# title: Image is pinned by digest
# description: The promoted image reference must be pinned by digest, not a floating tag.
# custom:
#   short_name: image_pinned_by_digest
#   failure_msg: Image reference is not pinned by digest
deny contains result if {
	not contains(input.image.ref, "@sha256:")
	result := {
		"code": "parasol.image_pinned_by_digest",
		"msg": "Image reference is not pinned by digest",
	}
}

# METADATA
# title: The image is the portal
# description: This policy covers the portal image only. Any other image is refused, whoever built and signed it.
# custom:
#   short_name: image_is_the_portal
#   failure_msg: This policy covers the portal image only
deny contains result if {
	not contains(input.image.ref, "/parasol-portal@")
	result := {
		"code": "parasol.image_is_the_portal",
		"msg": "This policy covers the portal image only",
	}
}

# METADATA
# title: Built by the expected pipeline
# description: >-
#   A SLSA provenance attestation from Tekton Chains states that task build-container of parasol-portal-secure-build
#   built this image. (Chains attests the TaskRun when it finishes; the PipelineRun's own provenance only exists after
#   the whole run, so after this check.)
# custom:
#   short_name: built_by_expected_pipeline
#   failure_msg: No Tekton Chains provenance from the expected pipeline
deny contains result if {
	not built_by_expected_pipeline
	result := {
		"code": "parasol.built_by_expected_pipeline",
		"msg": "No Tekton Chains provenance from parasol-portal-secure-build (task build-container)",
	}
}

built_by_expected_pipeline if {
	some att in input.attestations
	att.statement.predicateType == "https://slsa.dev/provenance/v0.2"
	p := att.statement.predicate
	p.builder.id == "https://tekton.dev/chains/v2"
	p.buildType == "tekton.dev/v1/TaskRun"
	p.invocation.environment.labels["tekton.dev/pipeline"] == "parasol-portal-secure-build"
	p.invocation.environment.labels["tekton.dev/pipelineTask"] == "build-container"
}
