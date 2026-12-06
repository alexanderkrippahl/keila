// Run in cua_repl with the production-source harness tab on visual-editor.html.
// The old editor fails at getByLabel("Button-Text") in content mode. The test
// drives visible controls and checks the actual submitted MJML/JSON, not mocks
// of the component model. It never connects to production or sends a message.
async function checkButtonEditing(tab) {
  const check = (condition, message) => { if (!condition) throw new Error(message) }
  const observe = () => tab.getAXState({emit: false})
  const readResult = () => tab.playwright.evaluate(() => {
    const {saved, acknowledged} = JSON.parse(document.querySelector("#result").textContent)
    return {
      acknowledged: saved.mjml_body === acknowledged.mjml_body,
      url: saved.mjml_body.includes('href="https://lichtamstein.de/gaesteabend?termin=1&quelle=newsletter"'),
      text: saved.mjml_body.includes("Anmeldung &amp; Rückfragen"),
      project: saved.json_body.includes("Anmeldung")
    }
  })
  await tab.reload()
  await tab.playwright.getByRole("button", {name: "Layout gestalten", exact: true}).click()
  await observe()
  await tab.playwright.locator("[data-blocks]").getByText("Button", {exact: true}).click()
  await tab.playwright.getByRole("button", {name: "Inhalte bearbeiten", exact: true}).click()
  await observe()
  check(await tab.playwright.getByLabel("Button-Text", {exact: true}).isVisible(), "No button text field in content mode")
  await tab.playwright.frameLocator("iframe.gjs-frame").getByText("Mehr erfahren", {exact: true}).dblclick()
  await observe()
  await tab.playwright.getByLabel("Button-Text", {exact: true}).fill("Anmeldung & Rückfragen")
  await tab.playwright.getByLabel("Zieladresse", {exact: true}).fill("https://lichtamstein.de/gaesteabend?termin=1&quelle=newsletter")
  await tab.playwright.getByRole("button", {name: "Speichern", exact: true}).click()
  await observe()
  const saved = await readResult()
  check(Object.values(saved).every(Boolean), `Incorrect submitted state: ${JSON.stringify(saved)}`)
  await tab.playwright.getByRole("button", {name: "Wieder öffnen", exact: true}).click()
  await tab.playwright.frameLocator("iframe.gjs-frame").getByText("Anmeldung & Rückfragen", {exact: true}).click()
  await observe()
  const reopened = await tab.playwright.evaluate(() => ({
    text: document.querySelector('[data-content-field="text"]').value,
    href: document.querySelector('[data-content-field="href"]').value
  }))
  check(reopened.text === "Anmeldung & Rückfragen", "Button text lost on reopen")
  check(reopened.href === "https://lichtamstein.de/gaesteabend?termin=1&quelle=newsletter", "Button URL lost on reopen")
  return {passed: true, saved, reopened}
}
