// The four boxes refer to the locked camera in Breakers.jsonl.
// The reference is supplied by the reviewer and stays outside the project.
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const [reference, capture = fileURLToPath(new URL('../Review/Breakers.mp4', import.meta.url))] = process.argv.slice(2)
if (!reference) {
  console.error('Usage: node CompareWater.mjs REFERENCE.mp4 [CAPTURE.mp4]')
  process.exit(2)
}

const fps = 24, width = 320, height = 180, threshold = 148
const boxes = {
  crest: [65, 0, 319, 67],
  top: [94, 58, 287, 103],
  ledge: [42, 98, 312, 150],
  pool: [0, 151, 320, 180],
}
const round = value => Math.round(value * 1000) / 1000

function measure(path) {
  const pixels = execFileSync('ffmpeg', [
    '-nostdin', '-v', 'error', '-threads', '2', '-filter_threads', '1', '-i', path,
    '-vf', `fps=${fps},scale=${width}:${height}:flags=area`,
    '-frames:v', String(fps * 10), '-an', '-f', 'rawvideo', '-pix_fmt', 'rgb24', 'pipe:1',
  ], { maxBuffer: 44 * 1024 * 1024 })
  const stride = width * height * 3
  if (pixels.length !== stride * fps * 10) throw new Error('Expected at least ten seconds of video in ' + path)
  const result = {}
  for (const [zone, [left, top, right, bottom]] of Object.entries(boxes)) {
    const area = (right - left) * (bottom - top)
    const frames = []
    for (let offset = 0; offset < pixels.length; offset += stride) {
      let count = 0
      for (let y = top; y < bottom; y++) {
        // Decode each clip with its own YCbCr matrix, then use identical
        // Rec. 709 luma weights on both sets of display RGB values.
        for (let x = left; x < right; x++) {
          const p = offset + (y * width + x) * 3
          const luma = 2126 * pixels[p] + 7152 * pixels[p + 1] + 722 * pixels[p + 2]
          count += luma > threshold * 10000
        }
      }
      frames.push(round(count * 100 / area))
    }
    function peak(start, end) {
      const percent = Math.max(...frames.slice(start * fps, end * fps))
      const frame = frames.indexOf(percent, start * fps)
      return { frame, seconds: round(frame / fps), percent }
    }
    const perSecond = Array.from({ length: 10 }, (_, s) =>
      round(frames.slice(s * fps, (s + 1) * fps).reduce((sum, x) => sum + x) / fps))
    result[zone] = { wash: peak(1, 5), surge: peak(5, 10), perSecond }
  }
  return result
}

const source = measure(reference), render = measure(capture)
const comparison = {}
for (const zone of Object.keys(boxes)) {
  const delta = event => render[zone][event].frame - source[zone][event].frame
  comparison[zone] = { source: source[zone], render: render[zone], washOffsetFrames: delta('wash'), surgeOffsetFrames: delta('surge') }
}
console.log(JSON.stringify({ fps, width, height, threshold, boxes, comparison }, null, 2))
