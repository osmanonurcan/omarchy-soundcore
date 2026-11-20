const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const rootDir = path.resolve(__dirname, "..")
const qmlFiles = fs.readdirSync(rootDir).filter(f => f.endsWith(".qml"))

function stripComments(src) {
  return src.replace(/\/\*[\s\S]*?\*\//g, "").replace(/\/\/.*$/gm, "")
}

test("no QML file instantiates TextField, TextInput, or TextArea", () => {
  for (const file of qmlFiles) {
    const code = stripComments(fs.readFileSync(path.join(rootDir, file), "utf8"))
    assert.doesNotMatch(code, /\b(?:TextField|TextInput|TextArea)\s*\{/, `${file} must not instantiate TextField/TextInput/TextArea`)
    if (file !== "PlainTextField.qml") {
      assert.doesNotMatch(code, /\bTextEdit\s*\{/, `${file} must use PlainTextField instead of raw TextEdit`)
    }
  }
})

test("PlainTextField uses TextEdit and blocks keyboard and middle-click paste", () => {
  const src = stripComments(fs.readFileSync(path.join(rootDir, "PlainTextField.qml"), "utf8"))
  assert.match(src, /\bTextEdit\s*\{/)
  assert.match(src, /Keys\.priority:\s*Keys\.BeforeItem/)
  assert.match(src, /StandardKey\.Paste/)
  assert.match(src, /Qt\.Key_Paste/)
  assert.match(src, /Qt\.ControlModifier/)
  assert.match(src, /Qt\.Key_V/)
  assert.match(src, /Qt\.ShiftModifier/)
  assert.match(src, /Qt\.Key_Insert/)
  assert.match(src, /acceptedButtons:\s*Qt\.MiddleButton/)
})
