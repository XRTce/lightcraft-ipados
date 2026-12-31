// Trains the defringe model on the Mac's graphics chip, with nothing but Apple's own frameworks. See README.md.
//     swiftc -O train.swift -o train && ./train <data> <weights> [steps]
import Foundation
import Metal
import MetalPerformanceShadersGraph

let args = CommandLine.arguments
let steps = args.count > 3 ? Int(args[3])! : 20_000
let batch = 16, tile = 256, planes = 8
let data = try Data(contentsOf: URL(filePath: args[1]), options: .alwaysMapped)
let bytes = planes * tile * tile * 2, count = data.count / bytes, held = min(128, count / 10)

// The same as in src/onnx.rs.
let layers: [(name: String, from: Int, to: Int, side: Int)] = [
    ("a1", 20, 24, 3), ("a2", 24, 24, 3), ("b1", 24, 48, 3), ("b2", 48, 48, 3), ("c1", 48, 72, 3), ("c2", 72, 72, 3),
    ("bu", 72, 48, 2), ("b3", 96, 48, 3), ("au", 48, 24, 2), ("a3", 48, 24, 3), ("a4", 24, 12, 3),
]

let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!, graph = MPSGraph()
var random = SystemRandomNumberGenerator()
func normal() -> Float { Float((-2 * log(Double.random(in: 1e-9..<1))).squareRoot() * cos(2 * .pi * Double.random(in: 0..<1))) }

var variables: [MPSGraphTensor] = [], weights: [String: (w: MPSGraphTensor, b: MPSGraphTensor)] = [:]
for l in layers {
    let shape = l.side == 2 ? [l.from, l.to, 2, 2] : [l.to, l.from, l.side, l.side]
    let spread = (l.name == "a4" ? 0.1 : 1.4) / Float((l.side == 2 ? l.from : l.from * l.side * l.side)).squareRoot()
    let start = (0..<shape.reduce(1, *)).map { _ in normal() * spread }
    // (the gate begins half closed)
    let bias = (0..<l.to).map { Float(l.name == "a4" && $0 >= 8 ? -1 : 0) }
    let w = graph.variable(with: start.withUnsafeBytes { Data($0) }, shape: shape as [NSNumber], dataType: .float32, name: l.name)
    let b = graph.variable(with: bias.withUnsafeBytes { Data($0) }, shape: [1, l.to as NSNumber, 1, 1], dataType: .float32, name: l.name + "b")
    weights[l.name] = (w, b)
    variables += [w, b]
}

func layer(_ name: String, _ x: MPSGraphTensor, isLast: Bool = false) -> MPSGraphTensor {
    let (w, b) = weights[name]!, l = layers.first { $0.name == name }!
    var y: MPSGraphTensor
    if l.side == 2 {
        let how = MPSGraphConvolution2DOpDescriptor(strideInX: 2, strideInY: 2, dilationRateInX: 1, dilationRateInY: 1, groups: 1, paddingStyle: .TF_VALID, dataLayout: .NCHW, weightsLayout: .OIHW)!
        let s = x.shape!.map(\.intValue)
        y = graph.convolutionTranspose2D(x, weights: w, outputShape: [batch, l.to, s[2] * 2, s[3] * 2] as [NSNumber], descriptor: how, name: nil)
    } else {
        let how = MPSGraphConvolution2DOpDescriptor(strideInX: 1, strideInY: 1, dilationRateInX: 1, dilationRateInY: 1, groups: 1, paddingStyle: .explicit, dataLayout: .NCHW, weightsLayout: .OIHW)!
        how.setExplicitPaddingWithPaddingLeft(1, paddingRight: 1, paddingTop: 1, paddingBottom: 1)
        y = graph.convolution2D(x, weights: w, descriptor: how, name: nil)
    }
    y = graph.addition(y, b, name: nil)
    return isLast ? y : graph.leakyReLU(with: y, alpha: 0.1, name: nil)
}
func pool(_ x: MPSGraphTensor) -> MPSGraphTensor {
    graph.maxPooling2D(withSourceTensor: x, descriptor: MPSGraphPooling2DOpDescriptor(kernelWidth: 2, kernelHeight: 2, strideInX: 2, strideInY: 2, paddingStyle: .TF_VALID, dataLayout: .NCHW)!, name: nil)
}
func constant(_ v: Double) -> MPSGraphTensor { graph.constant(v, dataType: .float32) }

let given = graph.placeholder(shape: [batch, planes, tile, tile] as [NSNumber], dataType: .float16, name: nil)
let all = graph.cast(given, to: .float32, name: nil)
func part(_ from: Int, _ length: Int, of x: MPSGraphTensor) -> MPSGraphTensor { graph.sliceTensor(x, dimension: 1, start: from, length: length, name: nil) }
let input = graph.space(toDepth2DTensor: part(0, 5, of: all), widthAxis: 3, heightAxis: 2, depthAxis: 1, blockSize: 2, usePixelShuffleOrder: true, name: nil)
let a = layer("a2", layer("a1", input)), b = layer("b2", layer("b1", pool(a))), c = layer("c2", layer("c1", pool(b)))
let d = layer("b3", graph.concatTensors([layer("bu", c), b], dimension: 1, name: nil))
let e = layer("a4", layer("a3", graph.concatTensors([layer("au", d), a], dimension: 1, name: nil)), isLast: true)
let raw = graph.depth(toSpace2DTensor: e, widthAxis: 3, heightAxis: 2, depthAxis: 1, blockSize: 2, usePixelShuffleOrder: true, name: nil)

// What LightCraft makes of it, as far as it can be learned from.
let gate = graph.multiplication(graph.sigmoid(with: part(2, 1, of: raw), name: nil), part(7, 1, of: all), name: nil)
let change = graph.multiplication(graph.multiplication(graph.tanh(with: part(0, 2, of: raw), name: nil), gate, name: nil), constant(0.15), name: nil)
let seen = part(1, 2, of: all), wanted = part(5, 2, of: all)
let off = graph.absolute(with: graph.subtraction(graph.addition(seen, change, name: nil), wanted, name: nil), name: nil)
let was = graph.absolute(with: graph.subtraction(seen, wanted, name: nil), name: nil)
// (fringes are few pixels; and a colour that is right must stay, above all a strong one)
let fringe = graph.minimum(graph.multiplication(graph.reductionSum(with: was, axis: 1, name: nil), constant(300), name: nil), constant(12), name: nil)
let strong = graph.multiplication(graph.reductionSum(with: graph.absolute(with: seen, name: nil), axis: 1, name: nil), constant(40), name: nil)
let weight = graph.addition(graph.addition(fringe, strong, name: nil), constant(1), name: nil)
let loss = graph.multiplication(graph.mean(of: graph.multiplication(off, weight, name: nil), axes: [0, 1, 2, 3], name: nil), constant(100), name: nil)

let rate = graph.placeholder(shape: [1], dataType: .float32, name: nil), now = graph.placeholder(shape: [1], dataType: .float32, name: nil)
let slopes = graph.gradients(of: loss, with: variables, name: nil)
var changes: [MPSGraphOperation] = []
for v in variables {
    let g = slopes[v]!, zero = Data(count: v.shape!.map(\.intValue).reduce(1, *) * 4)
    let m = graph.variable(with: zero, shape: v.shape!, dataType: .float32, name: nil), s = graph.variable(with: zero, shape: v.shape!, dataType: .float32, name: nil)
    let m1 = graph.addition(graph.multiplication(m, constant(0.9), name: nil), graph.multiplication(g, constant(0.1), name: nil), name: nil)
    let s1 = graph.addition(graph.multiplication(s, constant(0.999), name: nil), graph.multiplication(graph.square(with: g, name: nil), constant(0.001), name: nil), name: nil)
    func right(_ x: MPSGraphTensor, _ keep: Double) -> MPSGraphTensor { graph.division(x, graph.subtraction(constant(1), graph.power(constant(keep), now, name: nil), name: nil), name: nil) }
    let step = graph.division(right(m1, 0.9), graph.addition(graph.squareRoot(with: right(s1, 0.999), name: nil), constant(1e-8), name: nil), name: nil)
    changes += [graph.assign(m, tensor: m1, name: nil), graph.assign(s, tensor: s1, name: nil), graph.assign(v, tensor: graph.subtraction(v, graph.multiplication(step, rate, name: nil), name: nil), name: nil)]
}

func feed(_ which: [Int]) -> MPSGraphTensorData {
    let buffer = device.makeBuffer(length: batch * bytes, options: .storageModeShared)!
    data.withUnsafeBytes { from in for (k, i) in which.enumerated() { memcpy(buffer.contents() + k * bytes, from.baseAddress! + i * bytes, bytes) } }
    return MPSGraphTensorData(buffer, shape: given.shape!, dataType: .float16)
}
func one(_ v: Float) -> MPSGraphTensorData { MPSGraphTensorData(device.makeBuffer(bytes: [v], length: 4, options: .storageModeShared)!, shape: [1], dataType: .float32) }
func read(_ t: MPSGraphTensorData) -> [Float] {
    var out = [Float](repeating: 0, count: t.shape.map(\.intValue).reduce(1, *))
    t.mpsndarray().readBytes(&out, strideBytes: nil)
    return out
}
func save() throws {
    let done = graph.run(with: queue, feeds: [:], targetTensors: variables, targetOperations: nil)
    var out = Data()
    for v in variables { read(done[v]!).withUnsafeBytes { out.append(contentsOf: $0) } }
    try out.write(to: URL(filePath: args[2]))
}

print("\(count) tiles, \(layers.map { ($0.from * $0.side * $0.side + 1) * $0.to }.reduce(0, +)) numbers to learn")
let start = Date.now
for step in 1...steps {
    let speed = 0.0015 * min(1, Float(step) / 300) * (0.02 + 0.98 * 0.5 * (1 + cos(.pi * Float(step) / Float(steps))))
    try autoreleasepool {
        let some = (0..<batch).map { _ in Int.random(in: held..<count, using: &random) }
        let feeds = [given: feed(some), rate: one(speed), now: one(Float(step))]
        if step % 1000 != 0 { graph.run(with: queue, feeds: feeds, targetTensors: [], targetOperations: changes); return }
        let mine = read(graph.run(with: queue, feeds: feeds, targetTensors: [loss], targetOperations: changes)[loss]!)[0]
        var kept: Float = 0
        for k in 0..<held / batch { kept += read(graph.run(with: queue, feeds: [given: feed(Array(k * batch..<(k + 1) * batch))], targetTensors: [loss], targetOperations: nil)[loss]!)[0] }
        print("step \(step)  loss \(mine)  on tiles it never saw \(kept / Float(held / batch))  \(Int(Date.now.timeIntervalSince(start))) s")
        fflush(stdout)
        try save()
    }
}
try save()
