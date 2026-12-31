//! The trained weights as an ONNX file, written by hand: the few fields the format needs.

/// (name, channels in, channels out, kernel side). The order and sizes `train.swift` has too.
const LAYERS: [(&str, usize, usize, usize); 11] = [
    ("a1", 20, 24, 3),
    ("a2", 24, 24, 3),
    ("b1", 24, 48, 3),
    ("b2", 48, 48, 3),
    ("c1", 48, 72, 3),
    ("c2", 72, 72, 3),
    ("bu", 72, 48, 2),
    ("b3", 96, 48, 3),
    ("au", 48, 24, 2),
    ("a3", 48, 24, 3),
    ("a4", 24, 12, 3),
];

fn varint(mut v: u64, out: &mut Vec<u8>) {
    while v >= 0x80 {
        out.push(v as u8 | 0x80);
        v >>= 7;
    }
    out.push(v as u8);
}
fn number(field: u64, v: u64, out: &mut Vec<u8>) {
    varint(field << 3, out);
    varint(v, out);
}
fn bytes(field: u64, v: &[u8], out: &mut Vec<u8>) {
    varint(field << 3 | 2, out);
    varint(v.len() as u64, out);
    out.extend_from_slice(v);
}

enum Attr<'a> {
    Ints(&'a str, &'a [u64]),
    Int(&'a str, u64),
    Float(&'a str, f32),
    Text(&'a str, &'a str),
}

fn node(op: &str, inputs: &[&str], output: &str, attrs: &[Attr]) -> Vec<u8> {
    let mut n = Vec::new();
    for i in inputs {
        bytes(1, i.as_bytes(), &mut n);
    }
    bytes(2, output.as_bytes(), &mut n);
    bytes(3, output.as_bytes(), &mut n);
    bytes(4, op.as_bytes(), &mut n);
    for attr in attrs {
        let mut a = Vec::new();
        let kind = match attr {
            Attr::Ints(name, v) => {
                bytes(1, name.as_bytes(), &mut a);
                v.iter().for_each(|&v| number(8, v, &mut a));
                7
            }
            Attr::Int(name, v) => {
                bytes(1, name.as_bytes(), &mut a);
                number(3, *v, &mut a);
                2
            }
            Attr::Float(name, v) => {
                bytes(1, name.as_bytes(), &mut a);
                varint(2 << 3 | 5, &mut a);
                a.extend_from_slice(&v.to_le_bytes());
                1
            }
            Attr::Text(name, v) => {
                bytes(1, name.as_bytes(), &mut a);
                bytes(4, v.as_bytes(), &mut a);
                3
            }
        };
        number(20, kind, &mut a);
        bytes(5, &a, &mut n);
    }
    n
}

fn tensor(name: &str, dims: &[usize], data: &[u8]) -> Vec<u8> {
    let mut t = Vec::new();
    dims.iter().for_each(|&d| number(1, d as u64, &mut t));
    number(2, 1, &mut t);
    bytes(8, name.as_bytes(), &mut t);
    bytes(9, data, &mut t);
    t
}

fn value(name: &str, dims: &[usize]) -> Vec<u8> {
    let (mut shape, mut kind, mut ty, mut v) = (Vec::new(), Vec::new(), Vec::new(), Vec::new());
    for &d in dims {
        let mut dim = Vec::new();
        number(1, d as u64, &mut dim);
        bytes(1, &dim, &mut shape);
    }
    number(1, 1, &mut kind);
    bytes(2, &shape, &mut kind);
    bytes(1, &kind, &mut ty);
    bytes(1, name.as_bytes(), &mut v);
    bytes(2, &ty, &mut v);
    v
}

pub fn write(weights: &[u8]) -> Result<Vec<u8>, String> {
    let (mut graph, mut rest) = (Vec::new(), weights);
    let mut tensors = Vec::new();
    for (name, cin, cout, k) in LAYERS {
        let dims = if k == 2 { [cin, cout, k, k] } else { [cout, cin, k, k] };
        let (w, r) = rest.split_at_checked(dims.iter().product::<usize>() * 4).ok_or("the weights are too short")?;
        let (b, r) = r.split_at_checked(cout * 4).ok_or("the weights are too short")?;
        rest = r;
        tensors.push(tensor(&format!("{name}.w"), &dims, w));
        tensors.push(tensor(&format!("{name}.b"), &[cout], b));
    }
    if !rest.is_empty() {
        return Err("the weights are too long".into());
    }
    let conv = [Attr::Ints("kernel_shape", &[3, 3]), Attr::Ints("pads", &[1, 1, 1, 1])];
    let half = [Attr::Ints("kernel_shape", &[2, 2]), Attr::Ints("strides", &[2, 2])];
    for (op, inputs, name) in [
        ("Conv", ["input", ""], "a1"),
        ("Conv", ["a1", ""], "a2"),
        ("MaxPool", ["a2", ""], "ap"),
        ("Conv", ["ap", ""], "b1"),
        ("Conv", ["b1", ""], "b2"),
        ("MaxPool", ["b2", ""], "bp"),
        ("Conv", ["bp", ""], "c1"),
        ("Conv", ["c1", ""], "c2"),
        ("ConvTranspose", ["c2", ""], "bu"),
        ("Concat", ["bu", "b2"], "bj"),
        ("Conv", ["bj", ""], "b3"),
        ("ConvTranspose", ["b3", ""], "au"),
        ("Concat", ["au", "a2"], "aj"),
        ("Conv", ["aj", ""], "a3"),
        ("Conv", ["a3", ""], "a4"),
        ("DepthToSpace", ["a4", ""], "output"),
    ] {
        let (w, b, linear) = (format!("{name}.w"), format!("{name}.b"), format!("{name}.linear"));
        let made = match op {
            "MaxPool" => node(op, &inputs[..1], name, &half),
            "Concat" => node(op, &inputs, name, &[Attr::Int("axis", 1)]),
            "DepthToSpace" => node(op, &inputs[..1], name, &[Attr::Int("blocksize", 2), Attr::Text("mode", "CRD")]),
            _ => {
                let out = if name == "a4" { name } else { &linear };
                node(op, &[inputs[0], &w, &b], out, if op == "Conv" { &conv } else { &half })
            }
        };
        bytes(1, &made, &mut graph);
        if op.starts_with("Conv") && name != "a4" {
            bytes(1, &node("LeakyRelu", &[&linear], name, &[Attr::Float("alpha", 0.1)]), &mut graph);
        }
    }
    bytes(2, b"defringe", &mut graph);
    tensors.iter().for_each(|t| bytes(5, t, &mut graph));
    bytes(11, &value("input", &[1, 20, 128, 128]), &mut graph);
    bytes(12, &value("output", &[1, 3, 256, 256]), &mut graph);
    let (mut model, mut opset) = (Vec::new(), Vec::new());
    number(1, 8, &mut model);
    bytes(2, b"lightcraft-ipados tools/defringe", &mut model);
    bytes(7, &graph, &mut model);
    number(2, 13, &mut opset);
    bytes(8, &opset, &mut model);
    Ok(model)
}
