# Tests of ec-policy.rego, without a cluster: opa test gitops/platform/pipeline/eval
# Made-up references and attestations. What Conforma checks itself (signatures, Rekor) is not tested here.
package parasol_test

import data.parasol
import rego.v1

digest := "@sha256:0000000000000000000000000000000000000000000000000000000000000000"

repository := "image-registry.openshift-image-registry.svc:5000/parasol-build/parasol-portal"

portal := concat("", [repository, digest])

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

built(ref) := codes(image(ref, "parasol-portal-secure-build", "build-container"))

# as scripts/itsm-promote-bypass.sh passes it
test_the_portal_is_accepted if codes(good) == set()

# as the release passes it: output-image of pipeline.yaml, then @ and the digest (task verify-conforma)
test_the_portal_with_the_tag_of_the_release_is_accepted if built(concat("", [repository, ":signed", digest])) == set()

test_a_tag_alone_or_a_broken_digest_is_refused if {
	built(concat("", [repository, ":signed"])) == {"parasol.image_pinned_by_digest"}
	built(repository) == {"parasol.image_pinned_by_digest"}
	built(concat("", [repository, "@sha256:0000"])) == {"parasol.image_pinned_by_digest"}
}

test_a_second_digest_or_at_sign_is_refused if {
	every middle in ["@", "@x", "@sha256:0000", digest, ":signed@", ":signed@x"] {
		built(concat("", [repository, middle, digest])) == {"parasol.image_is_the_portal"}
	}
}

test_the_same_name_elsewhere_is_refused if {
	every r in [
		"registry.example/another/parasol-portal",
		"registry.example/parasol-build/parasol-portal",
		"image-registry.openshift-image-registry.svc:5000/another/parasol-portal",
		"registry.example/image-registry.openshift-image-registry.svc:5000/parasol-build/parasol-portal",
		"image-registry-openshift-image-registry.svc:5000/parasol-build/parasol-portal",
		"image-registry.openshift-image-registry.svc:5000/parasol-build/parasol-portal-2",
		"image-registry.openshift-image-registry.svc:5000/parasol-build/parasol-portal:latest",
	] {
		built(concat("", [r, digest])) == {"parasol.image_is_the_portal"}
	}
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
