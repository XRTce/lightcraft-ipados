# Contributing

Everything helps: a bug report, a try on your iPad, a translation, code.

- **Bug:** open an issue with the form. For a photo that comes out wrong, say the camera and the raw format.
- **Tried it on a real iPad:** the points in [ROADMAP.md](ROADMAP.md) marked *device* can only be answered that way. Tell us in an issue.
- **Translation:** the texts are in `App/Resources/*.xcstrings`, English is the key. The engine's texts come from LightCraft's own translations.
- **Code:** fork, branch, pull request into `main`. For anything large, open an issue first so two people do not do the same.

Before a pull request:

| You changed | Run |
|---|---|
| `bridge/` | `cargo fmt`, `cargo clippy --all-targets -- -D warnings` and `cargo test`, in `bridge/` (Linux or Mac) |
| `App/` | `scripts/generate.sh sim`, then `scripts/test-some.sh` with the tests that touch it |

The rest runs on GitHub. How the app is built is in [DESIGN.md](DESIGN.md) and [ARCHITECTURE.md](ARCHITECTURE.md), the rules for people and AI
agents in [AGENTS.md](AGENTS.md). If an AI agent wrote a good part of your change, say so in the pull request.

Clean room: do not copy another product's code, assets or wording, and do not read GPL, LGPL or AGPL source for this.

**A fault in the engine** (colours, raw formats, masks, export) belongs to [LightCraft](https://github.com/storytold/lightcraft) if the desktop app
has it too. `engine/` is never changed here.

What you contribute is under MIT or Apache-2.0, like the rest.
