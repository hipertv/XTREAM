// Biblioteca compartilhada dos hooks de sincronização XUI (xui_sync.pb.js).
// Carregada dentro de cada callback via require(__hooks + '/xui_sync_lib.js')
// porque callbacks do JSVM rodam em pool separado (convenção deste projeto).

/**
 * Login REAL no painel 3X-UI/XUI. Devolve o cookie de sessão.
 * 3X-UI (WebStream 0.3.x) usa POST /login (form-encoded) + Set-Cookie.
 */
function xuiLogin(base, username, password) {
  const res = $http.send({
    url: base.replace(/\/+$/, '') + '/login',
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: 'username=' + encodeURIComponent(username) + '&password=' + encodeURIComponent(password),
    timeout: 10,
  })
  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw new Error('LOGIN_HTTP_' + res.statusCode)
  }
  let cookie = ''
  const headers = res.headers || {}
  Object.keys(headers).forEach((hn) => {
    if (String(hn).toLowerCase() === 'set-cookie') {
      const v = headers[hn]
      cookie = Array.isArray(v) ? v.join('; ') : String(v)
    }
  })
  if (!cookie) throw new Error('SEM_SESSAO')
  return cookie
}

/** GET JSON autenticado no painel. Lança erros com códigos curtos. */
function xuiGetJson(base, path, cookie) {
  const res = $http.send({
    url: base.replace(/\/+$/, '') + path,
    method: 'GET',
    headers: { Cookie: cookie },
    timeout: 15,
  })
  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw new Error('HTTP_' + res.statusCode)
  }
  try {
    return JSON.parse(res.body)
  } catch (_) {
    throw new Error('RESPOSTA_INVALIDA')
  }
}

/** Lista todos os inbounds do painel (cada inbound traz clientStats). */
function xuiListInbounds(base, cookie) {
  const resp = xuiGetJson(base, '/panel/api/inbounds/list', cookie)
  const obj = resp && resp.obj ? resp.obj : []
  return Array.isArray(obj) ? obj : []
}

/** Valida credencial do servidor; devolve { error } ou { url, username, password }. */
function serverCredential(server) {
  const url = server.getString('api_url')
  if (!url) return { error: 'Servidor sem URL de API configurada' }
  const apiKey = server.getString('api_key')
  const masterUser = server.getString('master_username')
  const masterPass = server.getString('master_password')
  if (!apiKey && (!masterUser || !masterPass)) {
    return {
      error:
        'Servidor aguardando credencial de API (api_key ou master_username/master_password). Nada foi executado.',
    }
  }
  return { url: url.replace(/\/+$/, ''), username: masterUser, password: apiKey || masterPass }
}

/** Mensagens de erro em PT-BR a partir do código curto do xuiLogin. */
function loginErrorMessage(err) {
  const code = err && err.message ? String(err.message) : 'erro de rede'
  const map = {
    LOGIN_HTTP_401: 'Credencial recusada pelo painel (usuário/senha inválidos)',
    LOGIN_HTTP_404: 'Endpoint de login não encontrado neste painel (verifique a URL da API)',
    LOGIN_HTTP_403: 'Painel recusou o acesso (IP bloqueado ou Cloudflare)',
    SEM_SESSAO: 'Painel não devolveu sessão válida após o login',
    RESPOSTA_INVALIDA: 'Painel respondeu em formato inesperado',
  }
  return map[code] || 'Falha de comunicação com o painel XUI: ' + code
}

/** Registro de auditoria padronizado (best-effort). */
function auditLog(app, tenantId, actorId, action, entity, entityId, details) {
  try {
    const audit = new Record(app.findCollectionByNameOrId('audit_log'))
    audit.set('tenant_id', tenantId)
    audit.set('actor_id', actorId)
    audit.set('action', action)
    audit.set('entity', entity)
    audit.set('entity_id', entityId)
    audit.set('details', details || {})
    app.save(audit)
  } catch (_) {}
}

module.exports = {
  xuiLogin,
  xuiGetJson,
  xuiListInbounds,
  serverCredential,
  loginErrorMessage,
  auditLog,
}
