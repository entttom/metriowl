// LiveView hooks of the auth area. Each area owns exactly one file; app.js merges them.
//
// PasskeyLogin    – PasskeyLogin.tsx / ServerPasskeyLogin.tsx: options → navigator.credentials.get → verify → redirect
// PasskeyRegister – PasskeyRegister.tsx: step-up fields → options → navigator.credentials.create → verify → reload
//
// Options and responses use the WebAuthn JSON shapes (base64url fields), like @simplewebauthn/browser did.

const toBuffer = (value) => {
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/")
  const padded = base64 + "=".repeat((4 - (base64.length % 4)) % 4)
  const binary = atob(padded)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i)
  return bytes.buffer
}

const toBase64url = (buffer) => {
  if (!buffer) return null
  const bytes = new Uint8Array(buffer)
  let binary = ""
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i])
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

const descriptor = (credential) => ({...credential, id: toBuffer(credential.id)})

function creationOptions(json) {
  return {
    ...json,
    challenge: toBuffer(json.challenge),
    user: {...json.user, id: toBuffer(json.user.id)},
    excludeCredentials: (json.excludeCredentials || []).map(descriptor),
  }
}

function requestOptions(json) {
  return {...json, challenge: toBuffer(json.challenge), allowCredentials: (json.allowCredentials || []).map(descriptor)}
}

function registrationJSON(credential) {
  const response = credential.response
  return {
    id: credential.id,
    rawId: toBase64url(credential.rawId),
    type: credential.type,
    response: {
      clientDataJSON: toBase64url(response.clientDataJSON),
      attestationObject: toBase64url(response.attestationObject),
      transports: typeof response.getTransports === "function" ? response.getTransports() : [],
    },
    clientExtensionResults: typeof credential.getClientExtensionResults === "function" ? credential.getClientExtensionResults() : {},
    authenticatorAttachment: credential.authenticatorAttachment || undefined,
  }
}

function authenticationJSON(credential) {
  const response = credential.response
  return {
    id: credential.id,
    rawId: toBase64url(credential.rawId),
    type: credential.type,
    response: {
      clientDataJSON: toBase64url(response.clientDataJSON),
      authenticatorData: toBase64url(response.authenticatorData),
      signature: toBase64url(response.signature),
      userHandle: toBase64url(response.userHandle),
    },
    clientExtensionResults: typeof credential.getClientExtensionResults === "function" ? credential.getClientExtensionResults() : {},
    authenticatorAttachment: credential.authenticatorAttachment || undefined,
  }
}

async function postJSON(url, body) {
  const response = await fetch(url, {
    method: "POST",
    headers: {"Content-Type": "application/json", "Accept": "application/json"},
    credentials: "same-origin",
    cache: "no-store",
    body: JSON.stringify(body),
  })
  const payload = await response.json().catch(() => ({}))
  return {ok: response.ok, payload}
}

const supported = () => typeof window !== "undefined" && !!window.PublicKeyCredential && !!navigator.credentials

function setBusy(button, busy, label) {
  button.disabled = busy
  button.setAttribute("aria-busy", busy ? "true" : "false")
  button.textContent = busy ? label : button.dataset.label
}

const PasskeyLogin = {
  mounted() {
    this.onSubmit = (event) => {
      event.preventDefault()
      this.login()
    }
    this.el.addEventListener("submit", this.onSubmit)
  },
  destroyed() {
    this.el.removeEventListener("submit", this.onSubmit)
  },
  async login() {
    const d = this.el.dataset
    const button = this.el.querySelector("button[type=submit]")
    const errorBox = this.el.querySelector("[data-error]")
    errorBox.hidden = true
    setBusy(button, true, d.msgBusy)
    try {
      const email = (this.el.querySelector("input[name=email]").value || "").trim().toLowerCase()
      if (!email) throw new Error(d.msgEmail)
      if (!supported()) throw new Error(d.msgUnsupported)
      const options = await postJSON(`${d.endpoint}/options`, {email})
      if (!options.ok) throw new Error(options.payload.error || d.msgUnavailable)
      const credential = await navigator.credentials.get({publicKey: requestOptions(options.payload.options)})
      const verified = await postJSON(`${d.endpoint}/verify`, {challengeId: options.payload.challengeId, response: authenticationJSON(credential)})
      if (!verified.ok || !verified.payload.verified) throw new Error(verified.payload.error || d.msgFailed)
      window.location.assign(verified.payload.redirect || d.redirect || "/")
    } catch (error) {
      // WebAuthn cancellation/timeouts surface as NotAllowedError with a browser-specific English message.
      errorBox.textContent = error && error.name === "NotAllowedError" ? d.msgCancelled : (error && error.message) || String(error)
      errorBox.hidden = false
    } finally {
      setBusy(button, false, d.msgBusy)
    }
  },
}

const PasskeyRegister = {
  mounted() {
    this.onSubmit = (event) => {
      event.preventDefault()
      this.register()
    }
    this.el.addEventListener("submit", this.onSubmit)
  },
  destroyed() {
    this.el.removeEventListener("submit", this.onSubmit)
  },
  async register() {
    const d = this.el.dataset
    const button = this.el.querySelector("button[type=submit]")
    const errorBox = this.el.querySelector("[data-error]")
    const errorText = this.el.querySelector("[data-error-text]")
    const successBox = this.el.querySelector("[data-success]")
    const field = (name) => this.el.querySelector(`input[name=${name}]`)
    errorBox.hidden = true
    successBox.hidden = true
    setBusy(button, true, d.msgBusy)
    try {
      if (!supported()) throw new Error(d.msgUnsupported)
      const password = field("password").value
      const code = field("code").value
      if (!password && !code) throw new Error(d.msgConfirm)
      const options = await postJSON(`${d.base}/options`, {password, code})
      if (!options.ok) throw new Error(options.payload.error || d.msgOptions)
      const credential = await navigator.credentials.create({publicKey: creationOptions(options.payload.options)})
      const deviceName = field("deviceName").value.trim()
      const verified = await postJSON(`${d.base}/verify`, {challengeId: options.payload.challengeId, response: registrationJSON(credential), deviceName: deviceName || undefined})
      if (!verified.ok || !verified.payload.verified) throw new Error(verified.payload.error || d.msgVerify)
      field("password").value = ""
      field("code").value = ""
      successBox.textContent = d.msgAdded
      successBox.hidden = false
      window.location.reload()
    } catch (error) {
      // WebAuthn cancellation surfaces as NotAllowedError — show a calm, translated hint.
      errorText.textContent = error && error.name === "NotAllowedError" ? d.msgCancelled : (error && error.message) || String(error)
      errorBox.hidden = false
    } finally {
      setBusy(button, false, d.msgBusy)
    }
  },
}

export default {PasskeyLogin, PasskeyRegister}
