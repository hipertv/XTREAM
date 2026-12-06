// 0014 — Frente 2 (0.0.21): criptografia de credenciais de servidores XUI.
// Exigência do dono: "Não armazene API Key, Access Code ou senhas em texto
// plano". Os campos api_key e master_password em xui_servers passam a guardar
// AES-256-GCM com chave do secret XUI_CRED_KEY, formato "enc:v1:<iv>:<ct>".
//
// Idempotente: re-processa somente registros cujo valor não tem o prefixo
// "enc:v1:" (nunca decifra nem re-cifra o que já está cifrado). Nenhum
// registro é apagado; valores cifrados cujo secret não está disponível são
// apenas ignorados nesta execução e processados numa execução futura.
/// <reference path="../types.d.ts" />
migrate(
  (app) => {
    const cred = require(__hooks + '/xui_credentials.js')
    if (!cred) return
    let records
    try {
      records = app.findRecordsByFilter('xui_servers', 'id != ""', '', 0, 0)
    } catch (_) {
      return
    }
    records.forEach((rec) => {
      let touched = false
      ;['api_key', 'master_password'].forEach((field) => {
        const plain = rec.getString(field)
        if (!plain || cred.isEncryptedCredential(plain)) return
        const encrypted = cred.encryptCredential(plain)
        if (!encrypted) return // sem XUI_CRED_KEY: não grava em claro
        rec.set(field, encrypted)
        touched = true
      })
      if (touched) app.save(rec)
    })
  },
  (app) => {
    // Down: decifra de volta para texto plano (reversão consciente; a exigência
    // de não-texto-plano vale para cima, não para baixo).
    const cred = require(__hooks + '/xui_credentials.js')
    if (!cred) return
    let records
    try {
      records = app.findRecordsByFilter('xui_servers', 'id != ""', '', 0, 0)
    } catch (_) {
      return
    }
    records.forEach((rec) => {
      let touched = false
      ;['api_key', 'master_password'].forEach((field) => {
        const stored = rec.getString(field)
        if (!cred.isEncryptedCredential(stored)) return
        rec.set(field, cred.decryptCredential(stored))
        touched = true
      })
      if (touched) app.save(rec)
    })
  },
)
