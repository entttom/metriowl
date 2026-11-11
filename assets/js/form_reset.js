// Forms that are empty again after a successful action.
//
// A LiveView patch never clears what the user typed: even when the server renders a form under a new id, the
// existing fields are moved into it (function components such as <.field> keep their identity across patches).
// So the server says explicitly which form is done – `ReviewRelayWeb.FormReset.reset(socket, "form-id")` – and the
// form is set back to the values the server rendered. An "Add …" disclosure around it closes again.
export function installFormReset() {
  window.addEventListener("phx:form-reset", ({detail}) => {
    const form = detail && detail.id && document.getElementById(detail.id)
    if (!form || form.tagName !== "FORM") return
    form.reset()
    form.querySelectorAll("details.admSecretReplace[open]").forEach((details) => details.removeAttribute("open"))
    const disclosure = form.closest("details.admAdd")
    if (disclosure && disclosure.dataset.keepOpen !== "1") disclosure.removeAttribute("open")
  })
}
