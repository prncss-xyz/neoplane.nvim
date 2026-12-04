# neoplane.nvim

A Neovim plugin that manages terms (terminals and terminal-like buffers), agents and project artifacts from one place.

## Language

**Term**:
A managed item the user can list, count-address, show, hide and send strings to, scoped by a cwd.
_Avoid_: Terminal (when the item may have no job), instance

**Instance count**:
The number that uniquely addresses a live term across all terms, used as the count prefix.
_Avoid_: Id, index

**Pseudo-term**:
A term with no underlying job, such as the artifact term or an input term.
_Avoid_: Fake terminal

**Input term**:
A pseudo-term holding a text draft that is handed to the caller that opened it when submitted.
_Avoid_: Scratch input, floating input, prompt

**Submit**:
Handing an input term's draft to its caller, which ends the input term.

**Cancel**:
Ending an input term without handing its draft to anyone.
_Avoid_: Close (closing only hides)
