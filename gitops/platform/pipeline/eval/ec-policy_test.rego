# Tests of ec-policy.rego, without a cluster: opa test gitops/platform/pipeline/eval
# Made-up references and attestations. What Conforma checks itself (signatures, Rekor) is not tested here.
package desk_test

import data.desk
import rego.v1

digest := "@sha256:0000000000000000000000000000000000000000000000000000000000000000"

repository := "image-registry.openshift-image-registry.svc:5000/desk-build/desk-portal"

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

codes(x) := {r.code | some r in desk.deny with input as x}

good := image(portal, "desk-portal-secure-build", "build-container")

built(ref) := codes(image(ref, "desk-portal-secure-build", "build-container"))

# as scripts/itsm-promote-bypass.sh passes it
test_the_portal_is_accepted if codes(good) == set()

# as the release passes it: output-image of pipeline.yaml, then @ and the digest (task verify-conforma)
test_the_portal_with_the_tag_of_the_release_is_accepted if built(concat("", [repository, ":signed", digest])) == set()

test_a_tag_alone_or_a_broken_digest_is_refused if {
	built(concat("", [repository, ":signed"])) == {"desk.image_pinned_by_digest"}
	built(repository) == {"desk.image_pinned_by_digest"}
	built(concat("", [repository, "@sha256:0000"])) == {"desk.image_pinned_by_digest"}
}

test_a_second_digest_or_at_sign_is_refused if {
	every middle in ["@", "@x", "@sha256:0000", digest, ":signed@", ":signed@x"] {
		built(concat("", [repository, middle, digest])) == {"desk.image_is_the_portal"}
	}
}

test_the_same_name_elsewhere_is_refused if {
	every r in [
		"registry.example/another/desk-portal",
		"registry.example/desk-build/desk-portal",
		"image-registry.openshift-image-registry.svc:5000/another/desk-portal",
		"registry.example/image-registry.openshift-image-registry.svc:5000/desk-build/desk-portal",
		"image-registry-openshift-image-registry.svc:5000/desk-build/desk-portal",
		"image-registry.openshift-image-registry.svc:5000/desk-build/desk-portal-2",
		"image-registry.openshift-image-registry.svc:5000/desk-build/desk-portal:latest",
	] {
		built(concat("", [r, digest])) == {"desk.image_is_the_portal"}
	}
}

test_another_task_or_pipeline_is_refused if {
	codes(image(portal, "desk-portal-secure-build", "unit-tests")) == {"desk.built_by_expected_pipeline"}
	every pipeline in ["another-pipeline", "portal-secure-build", "desk-portal-secure-build-2", "Desk-Portal-Secure-Build", ""] {
		codes(image(portal, pipeline, "build-container")) == {"desk.built_by_expected_pipeline"}
	}
}

test_no_or_another_attestation_is_refused if {
	codes({"image": {"ref": portal}, "attestations": []}) == {"desk.built_by_expected_pipeline"}
	codes({"image": {"ref": portal}}) == {"desk.built_by_expected_pipeline"}
	codes(json.patch(good, [{"op": "replace", "path": "/attestations/0/statement/predicate/builder/id", "value": "x"}])) == {"desk.built_by_expected_pipeline"}
}

test_the_retired_vendor_build_is_refused if {
	vendor := concat("", ["registry.example/desk-build/currency-converter", digest])
	codes(image(vendor, "parasol-tool-onboarding", "build-onboarded-image")) == {"desk.image_is_the_portal", "desk.built_by_expected_pipeline"}
}

test_another_image_is_refused_whoever_built_it if {
	other := concat("", ["registry.example/desk-build/other", digest])
	codes(image(other, "desk-portal-secure-build", "build-container")) == {"desk.image_is_the_portal"}
	codes(image(other, "none", "none")) == {"desk.image_is_the_portal", "desk.built_by_expected_pipeline"}
}
