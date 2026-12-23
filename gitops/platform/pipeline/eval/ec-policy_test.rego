# Tests of ec-policy.rego, without a cluster: opa test gitops/platform/pipeline/eval
# Made-up references and attestations. What Conforma checks itself (signatures, Rekor) is not tested here.
package parasol_test

import data.parasol
import rego.v1

digest := "@sha256:0000000000000000000000000000000000000000000000000000000000000000"

portal := concat("", ["registry.example/parasol-build/parasol-portal", digest])

image(ref, pipeline, task) := {
	"image": {"ref": ref},
	"attestations": [{"statement": {
		"predicateType": "https://slsa.dev/provenance/v0.2",
		"predicate": {
			"builder": {"id": "https://tekton.dev/chains/v2"},
			"buildType": "tekton.dev/v1/TaskRun",
			"invocation": {"environment": {"labels": {"tekton.dev/pipeline": pipeline, "tekton.dev/pipelineTask": task}}},
		},
	}}],
}

codes(x) := {r.code | some r in parasol.deny with input as x}

good := image(portal, "parasol-portal-secure-build", "build-container")

test_the_portal_is_accepted if codes(good) == set()

test_a_tag_is_refused if {
	"parasol.image_pinned_by_digest" in codes(image("registry.example/parasol-build/parasol-portal:latest", "parasol-portal-secure-build", "build-container"))
}

test_another_task_or_pipeline_is_refused if {
	codes(image(portal, "parasol-portal-secure-build", "unit-tests")) == {"parasol.built_by_expected_pipeline"}
	codes(image(portal, "another-pipeline", "build-container")) == {"parasol.built_by_expected_pipeline"}
}

test_no_or_another_attestation_is_refused if {
	codes({"image": {"ref": portal}, "attestations": []}) == {"parasol.built_by_expected_pipeline"}
	codes({"image": {"ref": portal}}) == {"parasol.built_by_expected_pipeline"}
	codes(json.patch(good, [{"op": "replace", "path": "/attestations/0/statement/predicate/builder/id", "value": "x"}])) == {"parasol.built_by_expected_pipeline"}
}

test_the_retired_vendor_build_is_refused if {
	vendor := concat("", ["registry.example/parasol-build/currency-converter", digest])
	codes(image(vendor, "parasol-tool-onboarding", "build-onboarded-image")) == {"parasol.image_is_the_portal", "parasol.built_by_expected_pipeline"}
}

test_another_image_is_refused_whoever_built_it if {
	other := concat("", ["registry.example/parasol-build/other", digest])
	codes(image(other, "parasol-portal-secure-build", "build-container")) == {"parasol.image_is_the_portal"}
	codes(image(other, "none", "none")) == {"parasol.image_is_the_portal", "parasol.built_by_expected_pipeline"}
}
