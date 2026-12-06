import BlockEditor from "../js/campaign-editors/block/index"

window.setUnsavedReminder = () => {}

const waitFor = async (predicate) => {
  const until = Date.now() + 5000
  while (!predicate()) {
    if (Date.now() > until) throw new Error("Editor did not become ready")
    await new Promise(resolve => setTimeout(resolve, 20))
  }
}

const mountEditor = async (data, name) => {
  const section = document.createElement("section")
  section.innerHTML = `<h2>${name}</h2><div class="editor"></div><textarea aria-label="Saved editor JSON" rows="6"></textarea>`
  document.querySelector("#editors").append(section)
  const holder = section.querySelector(".editor")
  const source = section.querySelector("textarea")
  source.value = JSON.stringify(data)
  new BlockEditor(holder, source)
  await waitFor(() => holder.querySelector(".ce-header"))
  return {holder, source}
}

const save = async ({holder, source}) => {
  let saved = false
  source.addEventListener("input", () => { saved = true }, {once: true})
  holder.dispatchEvent(new FocusEvent("focusout", {bubbles: true}))
  await waitFor(() => saved)
  return JSON.parse(source.value)
}

const assert = (condition, message) => {
  if (!condition) throw new Error(message)
}

const run = async () => {
  const original = {blocks: [
    {type: "header", data: {text: "Gästeabend<br>Lorem Ipsum", level: 1}},
    {type: "paragraph", data: {text: "Mit freundlichen Grüßen<br>Garlef Hupfer"}}
  ]}
  const first = await mountEditor(original, "Original heading")
  assert(first.holder.querySelector(".ce-header br"), "Line break lost while loading the heading")
  const saved = await save(first)
  assert(saved.blocks[0].data.text === original.blocks[0].data.text, `Line break lost while saving: ${saved.blocks[0].data.text}`)
  assert(saved.blocks[1].data.text === original.blocks[1].data.text, "Paragraph line break changed")
  const second = await mountEditor(saved, "Reloaded heading")
  assert(second.holder.querySelector(".ce-header br"), "Line break lost after reloading")
  const savedAgain = await save(second)
  assert(savedAgain.blocks[0].data.text === original.blocks[0].data.text, "Line break lost after a second save")

  const formatted = await mountEditor({blocks: [
    {type: "header", data: {text: 'One<br onclick="alert(1)"><b>Two</b><br>Three', level: 2}}
  ]}, "Formatted heading and safe line breaks")
  const formattedSaved = await save(formatted)
  assert(formattedSaved.blocks[0].data.level === 2, "Heading level changed")
  assert(formattedSaved.blocks[0].data.text === "One<br><b>Two</b><br>Three", "Line break filtering or inline formatting changed")

  const reload = document.createElement("button")
  reload.textContent = "Reload edited heading"
  reload.onclick = async () => {
    try {
      const current = JSON.parse(first.source.value)
      const copy = await mountEditor(current, "Manually edited heading reloaded")
      const savedCopy = await save(copy)
      assert(savedCopy.blocks[0].data.text === current.blocks[0].data.text, "Edited heading changed after reload")
      document.querySelector("#result").textContent = `PASS: edited heading survived reload: ${savedCopy.blocks[0].data.text}`
    } catch (error) {
      document.querySelector("#result").textContent = `FAIL: ${error.message}`
    }
  }
  document.querySelector("#editors").prepend(reload)
  window.editorRoundtripResult = {passed: true, heading: savedAgain.blocks[0].data.text}
  document.querySelector("#result").textContent = "PASS: heading and paragraph line breaks survive loading, saving and reloading; inline formatting retained, event attributes removed."
}

run().catch(error => {
  window.editorRoundtripResult = {passed: false, error: error.message}
  document.querySelector("#result").textContent = `FAIL: ${error.message}`
})
