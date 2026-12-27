// WebAuthn helpers — base64url encode/decode for binary WebAuthn fields.

// Convert an ArrayBuffer to a base64url-encoded string.
function arrayBufferToBase64Url(buf) {
  const bytes = new Uint8Array(buf)
  let binary = ""
  for (let i = 0; i < bytes.byteLength; i++) {
    binary += String.fromCharCode(bytes[i])
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

// Convert a base64url-encoded string to an ArrayBuffer.
function base64UrlToArrayBuffer(str) {
  const raw = str.replace(/-/g, "+").replace(/_/g, "/")
  const padding = raw.length % 4 === 0 ? "" : "=".repeat(4 - (raw.length % 4))
  const binary = atob(raw + padding)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i)
  }
  return bytes.buffer
}

// Decode the server's base64url-encoded JSON options and convert all
// base64url-encoded values (challenge, user.id, credential ids) to ArrayBuffers
// before passing them to the WebAuthn API.
function prepareCreationOptions(options) {
  const pk = options.publicKey
  pk.challenge = base64UrlToArrayBuffer(pk.challenge)
  pk.user.id = base64UrlToArrayBuffer(pk.user.id)
  if (pk.excludeCredentials) {
    pk.excludeCredentials.forEach(c => { c.id = base64UrlToArrayBuffer(c.id) })
  }
  return pk
}

function prepareRequestOptions(options) {
  const pk = options.publicKey
  pk.challenge = base64UrlToArrayBuffer(pk.challenge)
  if (pk.allowCredentials) {
    pk.allowCredentials.forEach(c => { c.id = base64UrlToArrayBuffer(c.id) })
  }
  return pk
}

// Encode a PublicKeyCredential into a JSON-safe object with base64url-encoded
// binary fields.
function credentialToJson(cred) {
  const json = {
    id: cred.id,
    rawId: arrayBufferToBase64Url(cred.rawId),
    type: cred.type,
    response: {},
  }

  if (cred.response.attestationObject) {
    json.response.attestationObject = arrayBufferToBase64Url(cred.response.attestationObject)
  }
  if (cred.response.clientDataJSON) {
    json.response.clientDataJSON = arrayBufferToBase64Url(cred.response.clientDataJSON)
  }
  if (cred.response.authenticatorData) {
    json.response.authenticatorData = arrayBufferToBase64Url(cred.response.authenticatorData)
  }
  if (cred.response.signature) {
    json.response.signature = arrayBufferToBase64Url(cred.response.signature)
  }
  if (cred.response.userHandle) {
    json.response.userHandle = arrayBufferToBase64Url(cred.response.userHandle)
  }

  return json
}

// The promise never settles, so the page shows nothing more while the browser
// leaves it.
const leaving = () => new Promise(() => {})

function goTo(url) {
  window.location.href = url
  return leaving()
}

// Build the error that the page shows for a refused request.
async function responseError(res, fallback) {
  // The session ended, so the server redirected to the log in page.
  if (res.redirected) return goTo(res.url)
  if (res.status === 429) {
    const seconds = res.headers.get("Retry-After")
    return new Error(`Too many attempts. Try again in ${seconds} seconds.`)
  }
  const {error, reauthenticate} = await res.json().catch(() => ({}))
  // The log in is not recent. The page itself redirects to the log in page, and
  // the user returns to it.
  if (reauthenticate) {
    window.location.reload()
    return leaving()
  }
  // Without an error of its own, a 403 is an old CSRF token.
  if (res.status === 403 && !error) {
    return new Error("Your session ended. Reload the page and try again.")
  }
  return new Error(error || `${fallback}: ${res.status}`)
}

// ── Registration ────────────────────────────────────

export async function registerPasskey(startUrl, finishUrl, csrfToken, label) {
  // 1. Fetch creation options from the server
  const startRes = await fetch(startUrl, {
    method: "POST",
    headers: {
      "X-CSRF-Token": csrfToken,
      "Accept": "application/json",
    },
  })
  if (!startRes.ok) {
    throw await responseError(startRes, "Failed to start registration")
  }
  const options = await startRes.json()

  // 2. Ask the authenticator to create a credential
  const cred = await navigator.credentials.create({
    publicKey: prepareCreationOptions(options),
  })
  if (!cred) throw new Error("User cancelled or authenticator returned no credential")

  // 3. Encode and POST the credential to the server for verification
  const body = credentialToJson(cred)
  if (label) body.label = label

  const finishRes = await fetch(finishUrl, {
    method: "POST",
    headers: {
      "X-CSRF-Token": csrfToken,
      "Content-Type": "application/json",
      "Accept": "application/json",
    },
    body: JSON.stringify(body),
  })
  if (!finishRes.ok) {
    throw await responseError(finishRes, "Registration failed")
  }
  return await finishRes.json()
}

// ── Authentication ──────────────────────────────────

export async function authenticatePasskey(startUrl, finishUrl) {
  const csrfToken =
    document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""

  // 1. Fetch authentication options from the server
  const startRes = await fetch(startUrl, {
    method: "POST",
    headers: {
      "X-CSRF-Token": csrfToken,
      "Content-Type": "application/json",
      "Accept": "application/json",
    },
    body: "{}",
  })
  if (!startRes.ok) {
    throw await responseError(startRes, "Failed to start authentication")
  }
  const options = await startRes.json()

  // 2. Ask the authenticator to sign the assertion
  const cred = await navigator.credentials.get({
    publicKey: prepareRequestOptions(options),
  })
  if (!cred) throw new Error("User cancelled authentication")

  // 3. Encode and POST the assertion to the server for verification
  const finishRes = await fetch(finishUrl, {
    method: "POST",
    headers: {
      "X-CSRF-Token": csrfToken,
      "Content-Type": "application/json",
      "Accept": "application/json",
    },
    body: JSON.stringify(credentialToJson(cred)),
  })

  if (!finishRes.ok) {
    throw await responseError(finishRes, "Authentication failed")
  }

  // 4. Go to the address that the server names
  const {redirect} = await finishRes.json()
  await goTo(redirect)
}
