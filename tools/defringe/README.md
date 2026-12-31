# The model for AI Defringe

LightCraft can take colour fringes off with a trained model, but comes without one. This makes the small one in the app
(`App/Resources/defringe.onnx`): 191,676 weights, 769 KB, MIT or Apache-2.0 like the rest.

**What it learned from.** Only pictures made here: LightCraft's own generated demo scenes with branches, dots and shapes drawn into them, each once
clean and once with a fringe worked out the way a lens makes it (one colour less sharp, or shifted outwards, in linear light
that goes on above white). A third of the pictures have no fringe at all, so that it learns to leave real purple and green alone. No photo was used.

**How it does.** On 120 generated pictures it never saw, run by LightCraft's own code:

| Fringe | Taken off |
|---|---|
| Purple rims | 64 % |
| Green rims | 55 % |
| Red and cyan at opposite sides | 40 % |

Where there is no fringe the colour stays as it is; at worst, about 1 in 1000 strongly coloured pixels beside a hard edge loses visible colour.
It works on the edges of a photo only, on the processor, and once per photo: around half a minute for 24 megapixels on a Mac with M-series chip.

**Not known yet:** how it does on many real lenses. If it takes off too much or too little, turn down *AI Defringe Amount*, and tell us in an
issue with the lens and aperture.

## Making it again

On a Mac, in this folder. Needs about 9 GB of disk for the pictures and a quarter of an hour.

```sh
cargo run -- data /tmp/tiles.bin 8000 7                          # the pictures
swiftc -O train.swift -o /tmp/train && /tmp/train /tmp/tiles.bin /tmp/weights 26000
cargo run -- onnx /tmp/weights ../../App/Resources/defringe.onnx
cargo run -- eval ../../App/Resources/defringe.onnx /tmp/pictures   # the table above, and pictures: before, after, wanted
```

Then raise `version` and set `sha256` in `App/Resources/defringe-model.json`; the app puts the new one in place of its older one by itself.
What a model must look like is in `engine/docs/ai-defringe.md`.
