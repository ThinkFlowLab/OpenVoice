// Silero VAD v5 (MIT, host/sessions/models/LICENSE-silero-vad) scored in
// plain Rust. The weights are read from the same ONNX file the Python host
// bundles, so both hosts use one model. The steps follow the 16 kHz graph
// in silero_vad_16k_op15.onnx: a 64-sample right reflect pad, an STFT as a
// strided convolution, four Conv1d+ReLU layers, one LSTM cell, then ReLU,
// a 1x1 convolution and a sigmoid.
use std::{collections::HashMap, sync::LazyLock};

const MODEL: &[u8] = include_bytes!("../../../sessions/models/silero_vad_16k_op15.onnx");
const SAMPLES: usize = 512;
const CONTEXT: usize = 64;
const INPUT: usize = SAMPLES + CONTEXT;
const PADDED: usize = INPUT + CONTEXT;
const WINDOW: usize = 256;
const HOP: usize = 128;
const FRAMES: usize = (PADDED - WINDOW) / HOP + 1;
const BINS: usize = WINDOW / 2 + 1;
const HIDDEN: usize = 128;

static WEIGHTS: LazyLock<Weights> =
    LazyLock::new(|| Weights::parse(MODEL).expect("bundled Silero model is readable"));

/// Checks the embedded model once, so a bad file stops startup and not a session.
pub(crate) fn load() {
    LazyLock::force(&WEIGHTS);
}

struct Conv {
    weight: Vec<f32>,
    bias: Vec<f32>,
    outputs: usize,
    inputs: usize,
    stride: usize,
}

impl Conv {
    // Kernel 3 with one zero on each side, as every encoder layer uses.
    fn forward(&self, x: &[f32], len: usize) -> (Vec<f32>, usize) {
        let out_len = (len + 2 - 3) / self.stride + 1;
        let mut y = vec![0.0; self.outputs * out_len];
        for o in 0..self.outputs {
            for t in 0..out_len {
                let mut sum = self.bias[o];
                for i in 0..self.inputs {
                    let w = &self.weight[(o * self.inputs + i) * 3..][..3];
                    let row = &x[i * len..][..len];
                    for (k, &wk) in w.iter().enumerate() {
                        if let Some(&v) = (t * self.stride + k)
                            .checked_sub(1)
                            .and_then(|p| row.get(p))
                        {
                            sum += wk * v;
                        }
                    }
                }
                y[o * out_len + t] = sum.max(0.0);
            }
        }
        (y, out_len)
    }
}

struct Weights {
    basis: Vec<f32>,
    encoder: [Conv; 4],
    w_ih: Vec<f32>,
    w_hh: Vec<f32>,
    bias: Vec<f32>,
    out_weight: Vec<f32>,
    out_bias: f32,
}

impl Weights {
    fn parse(model: &[u8]) -> Option<Self> {
        let mut tensors = initializers(model)?;
        let mut take = |name: &str, dims: &[u64]| {
            let (shape, data) = tensors.remove(name)?;
            (shape == dims).then_some(data)
        };
        let mut conv = |n: usize, outputs: usize, inputs: usize, stride: usize| {
            Some(Conv {
                weight: take(
                    &format!("model.encoder.{n}.reparam_conv.weight"),
                    &[outputs as u64, inputs as u64, 3],
                )?,
                bias: take(
                    &format!("model.encoder.{n}.reparam_conv.bias"),
                    &[outputs as u64],
                )?,
                outputs,
                inputs,
                stride,
            })
        };
        let encoder = [
            conv(0, 128, BINS, 1)?,
            conv(1, 64, 128, 2)?,
            conv(2, 64, 64, 2)?,
            conv(3, 128, 64, 1)?,
        ];
        let gates = [4 * HIDDEN as u64, HIDDEN as u64];
        let basis = take(
            "model.stft.forward_basis_buffer",
            &[2 * BINS as u64, 1, WINDOW as u64],
        )?;
        let w_ih = take("model.decoder.rnn.weight_ih", &gates)?;
        let w_hh = take("model.decoder.rnn.weight_hh", &gates)?;
        let b_ih = take("model.decoder.rnn.bias_ih", &[4 * HIDDEN as u64])?;
        let b_hh = take("model.decoder.rnn.bias_hh", &[4 * HIDDEN as u64])?;
        let out_weight = take("model.decoder.decoder.2.weight", &[1, HIDDEN as u64, 1])?;
        let out_bias = take("model.decoder.decoder.2.bias", &[1])?[0];
        Some(Self {
            basis,
            encoder,
            w_ih,
            w_hh,
            bias: b_ih.iter().zip(&b_hh).map(|(a, b)| a + b).collect(),
            out_weight,
            out_bias,
        })
    }
}

/// One detector per session. It keeps the LSTM state and the last 64
/// samples, like `SileroVAD` in host/sessions/vad.py.
pub(super) struct Silero {
    h: [f32; HIDDEN],
    c: [f32; HIDDEN],
    context: [f32; CONTEXT],
}

impl Silero {
    pub(super) fn new() -> Self {
        Self {
            h: [0.0; HIDDEN],
            c: [0.0; HIDDEN],
            context: [0.0; CONTEXT],
        }
    }

    /// Speech probability for up to 512 PCM16 samples. A short final chunk
    /// is scored zero-padded, as the Python host does at stop.
    pub(super) fn probability(&mut self, chunk: &[u8]) -> f32 {
        let w = &*WEIGHTS;
        let mut x = [0.0f32; PADDED];
        x[..CONTEXT].copy_from_slice(&self.context);
        for (dst, s) in x[CONTEXT..INPUT].iter_mut().zip(chunk.as_chunks::<2>().0) {
            *dst = f32::from(i16::from_le_bytes(*s)) / 32768.0;
        }
        self.context.copy_from_slice(&x[SAMPLES..INPUT]);
        for j in 0..CONTEXT {
            x[INPUT + j] = x[INPUT - 2 - j];
        }

        let mut spectrum = vec![0.0f32; BINS * FRAMES];
        for f in 0..FRAMES {
            let frame = &x[f * HOP..][..WINDOW];
            let dot = |row: usize| -> f32 {
                let basis = &w.basis[row * WINDOW..][..WINDOW];
                basis.iter().zip(frame).map(|(a, b)| a * b).sum()
            };
            for b in 0..BINS {
                let (re, im) = (dot(b), dot(BINS + b));
                spectrum[b * FRAMES + f] = (re * re + im * im).sqrt();
            }
        }
        let (mut features, mut len) = (spectrum, FRAMES);
        for conv in &w.encoder {
            (features, len) = conv.forward(&features, len);
        }
        // The graph keeps the first time step of the last layer.
        let input: Vec<f32> = (0..HIDDEN).map(|i| features[i * len]).collect();

        let mut gates = w.bias.clone();
        for (j, gate) in gates.iter_mut().enumerate() {
            let ih = &w.w_ih[j * HIDDEN..][..HIDDEN];
            let hh = &w.w_hh[j * HIDDEN..][..HIDDEN];
            *gate += ih.iter().zip(&input).map(|(a, b)| a * b).sum::<f32>()
                + hh.iter().zip(&self.h).map(|(a, b)| a * b).sum::<f32>();
        }
        let mut logit = w.out_bias;
        for k in 0..HIDDEN {
            let i = sigmoid(gates[k]);
            let f = sigmoid(gates[HIDDEN + k]);
            let g = gates[2 * HIDDEN + k].tanh();
            let o = sigmoid(gates[3 * HIDDEN + k]);
            self.c[k] = f * self.c[k] + i * g;
            self.h[k] = o * self.c[k].tanh();
            logit += w.out_weight[k] * self.h[k].max(0.0);
        }
        sigmoid(logit)
    }
}

fn sigmoid(x: f32) -> f32 {
    1.0 / (1.0 + (-x).exp())
}

// The few protobuf fields needed to read float initializers:
// ModelProto.graph (7), GraphProto.initializer (5), and TensorProto
// dims (1), data_type (2), float_data (4), name (8) and raw_data (9).
enum Value<'a> {
    Int(u64),
    Bytes(&'a [u8]),
    Fixed32(u32),
}

fn take<'a>(buf: &mut &'a [u8], n: usize) -> Option<&'a [u8]> {
    let (head, rest) = buf.split_at_checked(n)?;
    *buf = rest;
    Some(head)
}

fn varint(buf: &mut &[u8]) -> Option<u64> {
    let mut value = 0;
    for shift in (0..64).step_by(7) {
        let byte = take(buf, 1)?[0];
        value |= u64::from(byte & 0x7f) << shift;
        if byte & 0x80 == 0 {
            return Some(value);
        }
    }
    None
}

fn fields(mut buf: &[u8]) -> impl Iterator<Item = Option<(u64, Value<'_>)>> {
    std::iter::from_fn(move || {
        if buf.is_empty() {
            return None;
        }
        Some((|| {
            let key = varint(&mut buf)?;
            let value = match key & 7 {
                0 => Value::Int(varint(&mut buf)?),
                1 => Value::Bytes(take(&mut buf, 8)?),
                2 => {
                    let n = usize::try_from(varint(&mut buf)?).ok()?;
                    Value::Bytes(take(&mut buf, n)?)
                }
                5 => Value::Fixed32(u32::from_le_bytes(take(&mut buf, 4)?.try_into().ok()?)),
                _ => return None,
            };
            Some((key >> 3, value))
        })())
    })
}

type Tensor = (Vec<u64>, Vec<f32>);

fn initializers(model: &[u8]) -> Option<HashMap<String, Tensor>> {
    let mut graph = None;
    for field in fields(model) {
        if let (7, Value::Bytes(g)) = field? {
            graph = Some(g);
        }
    }
    let mut tensors = HashMap::new();
    for field in fields(graph?) {
        if let (5, Value::Bytes(t)) = field? {
            let (name, tensor) = tensor(t)?;
            tensors.insert(name, tensor);
        }
    }
    Some(tensors)
}

fn tensor(buf: &[u8]) -> Option<(String, Tensor)> {
    let (mut dims, mut data, mut name, mut float) = (Vec::new(), Vec::new(), None, false);
    for field in fields(buf) {
        match field? {
            (1, Value::Int(d)) => dims.push(d),
            (1, Value::Bytes(mut packed)) => {
                while !packed.is_empty() {
                    dims.push(varint(&mut packed)?);
                }
            }
            (2, Value::Int(kind)) => float = kind == 1,
            (4, Value::Fixed32(bits)) => data.push(f32::from_bits(bits)),
            (4 | 9, Value::Bytes(bytes)) => data.extend(
                bytes
                    .as_chunks::<4>()
                    .0
                    .iter()
                    .map(|b| f32::from_le_bytes(*b)),
            ),
            (8, Value::Bytes(n)) => name = Some(String::from_utf8(n.to_vec()).ok()?),
            _ => {}
        }
    }
    let count: u64 = dims.iter().product();
    (float && data.len() as u64 == count).then_some((name?, (dims, data)))
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;

    // Integer-only, so the Python reference below rebuilds it exactly.
    pub(in crate::listen) fn signal(chunks: usize) -> Vec<u8> {
        let mut seed = 12345u32;
        (0..chunks * SAMPLES)
            .flat_map(|i| {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let noise = ((seed >> 16) as i32 - 32768) / 16;
                let phase = (i % 64) as i32;
                let tri = if phase < 32 { phase } else { 64 - phase } * 500 - 8000;
                let voiced = (4..12).contains(&(i / SAMPLES));
                ((noise + if voiced { tri } else { 0 }) as i16).to_le_bytes()
            })
            .collect()
    }

    // From host/sessions/vad.py's SileroVAD (onnxruntime 1.32) on signal(16).
    const REFERENCE: [f32; 16] = [
        0.237127, 0.131584, 0.071116, 0.057273, 0.930176, 0.927494, 0.944454, 0.95456, 0.937851,
        0.921989, 0.892724, 0.863657, 0.511531, 0.20047, 0.162149, 0.173552,
    ];

    #[test]
    fn matches_onnxruntime_on_the_bundled_model() {
        let mut vad = Silero::new();
        for (n, chunk) in signal(16).chunks(2 * SAMPLES).enumerate() {
            let p = vad.probability(chunk);
            assert!(
                (p - REFERENCE[n]).abs() < 1e-4,
                "chunk {n}: {p} vs {}",
                REFERENCE[n]
            );
        }
    }

    #[test]
    fn silence_scores_low_and_a_short_chunk_is_zero_padded() {
        let mut quiet = Silero::new();
        for _ in 0..20 {
            assert!(quiet.probability(&[0; 2 * SAMPLES]) < 0.35);
        }
        let tail = &signal(5)[4 * 2 * SAMPLES..][..300];
        let padded = [tail, &[0; 2 * SAMPLES - 300]].concat();
        let (mut a, mut b) = (Silero::new(), Silero::new());
        assert_eq!(a.probability(tail), b.probability(&padded));
        assert_eq!((a.h, a.c, a.context), (b.h, b.c, b.context));
    }

    #[test]
    fn rejects_truncated_or_mismatched_models() {
        assert!(Weights::parse(&MODEL[..MODEL.len() / 2]).is_none());
        assert!(Weights::parse(&[]).is_none());
    }
}
