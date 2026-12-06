# Coding standards

Rules for reviewers. They cover judgement calls that no automated check can enforce.

## Term start and failure paths

A change to how a term starts, stops or reports failure (`lua/neoplane/terms/terminal.lua`, `create_term.lua`, `terms.start` in `init.lua`) is traced through every entry path in [Term start flow](docs.md#term-start-flow):

- `Terminal:open` and `Terminal:spawn`
- the `Term:on_exit` restart
- `Term:focus` and `Term:put` on an existing term
- a start deferred past the caller by async command resolution

For each path, the review states:
- what is reported, and how many times;
- what the host window and the term's buffer look like afterwards;
- whether terms without the new behaviour keep HEAD's behaviour.

An untraced path is a finding.
