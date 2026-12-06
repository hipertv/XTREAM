// Biblioteca de criptografia de credenciais de servidores XUI (api_key,
// master_password) — Frente 2 da rodada 0.0.21.
//
// Exigência do dono: "Não armazene API Key, Access Code ou senhas em texto
// plano". Os valores são cifrados com AES-256-GCM (Web Crypto da JSVM do
// PocketBase) usando a chave do secret XUI_CRED_KEY. O valor gravado no banco
// tem o prefixo "enc:v1:" e é decodificado SOMENTE na memória, no momento do
// uso (serverCredential). Nenhuma rota devolve a credencial ao frontend — os
// campos já são hidden no schema e permanecem inalterados.
//
// Formato: enc:v1:<iv-base64>:<ciphertext-base64>
// A chave vem de $os.getenv('XUI_CRED_KEY'); ausente, a migração NÃO falha
// (idempotente) e recriptografa numa execução futura.

var CRED_PREFIX = 'enc:v1:'

function credKeyBytes() {
  var raw = String($os.getenv('XUI_CRED_KEY') || '').trim()
  if (!raw) return null
  // Normaliza a chave para 32 bytes (AES-256) a partir de qualquer entrada.
  var bytes = []
  for (var i = 0; i < raw.length; i++) {
    bytes.push(raw.charCodeAt(i) & 0xff)
  }
  while (bytes.length < 32) bytes.push(0)
  if (bytes.length > 32) bytes = bytes.slice(0, 32)
  return bytes
}

function toBase64(bytes) {
  var bin = ''
  for (var i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i])
  return btoa(bin)
}

function fromBase64(b64) {
  var bin = atob(b64)
  var out = []
  for (var i = 0; i < bin.length; i++) out.push(bin.charCodeAt(i))
  return out
}

/** Cifra texto plano → "enc:v1:<iv>:<ct>" (AES-256-GCM, iv aleatório por valor). */
function encryptCredential(plain) {
  var value = String(plain === undefined || plain === null ? '' : plain)
  if (!value || value.indexOf(CRED_PREFIX) === 0) return value // já cifrado/nada a fazer
  var keyBytes = credKeyBytes()
  if (!keyBytes) {
    // Sem secret: não grava em claro — devolve vazio e o hook reporta
    // "aguardando credencial" (a migração re-processa quando o secret existir).
    console.warn('xui_credentials: XUI_CRED_KEY ausente — credencial não armazenada')
    return ''
  }
  var iv = $security.randomString(12)
  var ivBytes = []
  for (var i = 0; i < iv.length; i++) ivBytes.push(iv.charCodeAt(i) & 0xff)
  var crypto = $security.crypto()
  var ct = crypto.aes.encrypt({
    key: toBase64(keyBytes),
    data: toBase64(
      ivBytes.concat(
        [].map.call(value, function (c) {
          return c.charCodeAt(0) & 0xff
        }),
      ),
    ),
  })
  return CRED_PREFIX + toBase64(ivBytes) + ':' + ct
}

/** Decifra "enc:v1:..." → texto plano SOMENTE na memória. Idempotente: texto
 * que não tem o prefixo é devolvido como está (dado legado ainda não cifrado). */
function decryptCredential(stored) {
  var value = String(stored === undefined || stored === null ? '' : stored)
  if (!value || value.indexOf(CRED_PREFIX) !== 0) return value
  var keyBytes = credKeyBytes()
  if (!keyBytes) return ''
  try {
    var parts = value.slice(CRED_PREFIX.length).split(':')
    var ivBytes = fromBase64(parts[0])
    var ctB64 = parts[1]
    var crypto = $security.crypto()
    var ptB64 = crypto.aes.decrypt({ key: toBase64(keyBytes), data: ctB64 })
    var ptBytes = fromBase64(ptB64)
    var out = ''
    for (var i = 0; i < ptBytes.length; i++) out += String.fromCharCode(ptBytes[i])
    return out
  } catch (err) {
    console.error('xui_credentials: falha ao decifrar credencial — ' + err)
    return ''
  }
}

/** true quando o valor já está no formato cifrado desta lib. */
function isEncryptedCredential(stored) {
  return String(stored || '').indexOf(CRED_PREFIX) === 0
}

module.exports = {
  encryptCredential: encryptCredential,
  decryptCredential: decryptCredential,
  isEncryptedCredential: isEncryptedCredential,
  CRED_PREFIX: CRED_PREFIX,
}
