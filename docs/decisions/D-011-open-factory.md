# D-011: Describe the contributor workflow with Open Factory

**Status:** Accepted as a trial, 2027-01-02. Phase 2 is [#441](https://github.com/ThinkFlowLab/OpenVoice/issues/441).

## Context

The contributor guide, skills and CI define how OpenVoice changes are reviewed.
A workflow graph makes handoffs and decisions easier to inspect together.

## Decision

Trial [Open Factory 0.2.0](https://github.com/warpdotdev/open-factory-spec/blob/131a6e04ef01c287967a0470a55a9cf48b05b907/SPEC.md)
as a description of the [issue-to-PR process](../contributors.md). The [blueprint](../../factory.yaml)
names the workers and proposed approval points. The model is deliberately unconfigured.
CI validates the files in a `factory` job that runs only when they change and is not a
required check. It never runs the workers, provisions runners or changes bot labels.

## Consequences

Keep the graph in sync when handoffs change. Existing CI rules enforce the recording ban and
README pairing. Human gates describe where to pause. Enforcing them before a PR needs an
executor and a separate review of credentials, permissions and failure handling.

For a local check, clone the spec at the revision in [CI](../../.github/workflows/ci.yml),
run `pip install -r .github/factory-requirements.txt` and
`FACTORY_SCHEMAS=/path/to/open-factory-spec/schemas python -m pytest -q .github/test_factory.py`.

Evaluate a review scorer and benchmark tasks pinned to OpenVoice commits in Phase 2 ([#441](https://github.com/ThinkFlowLab/OpenVoice/issues/441)).
Product settings, routing and MCP approvals remain separate decisions.

## Source

[OpenVoice #293](https://github.com/ThinkFlowLab/OpenVoice/issues/293)
