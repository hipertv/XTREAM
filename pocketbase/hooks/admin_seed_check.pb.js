//
// Gestor XUI — criação + prova da conta admin (v0.0.13).
//
// O seed por migração nunca enxergou o secret em contexto de migração, e o
// secret também não fica visível em $os.getenv/$secrets dentro do hook
// (comprovado na rodada 0.0.13). Caminho adotado (bootstrap único):
//   1. Se a conta NÃO existe, o hook gera uma senha forte aleatória
//      ($security.randomStringWithAlphabet), cria o registro via API do próprio
//      PocketBase ($http.send + PB_SUPERUSER_TOKEN) e devolve a senha na
//      resposta UMA ÚNICA VEZ (nunca em arquivo, migração, log ou commit).
//      A partir daí a rota nunca mais revela nada.
//   2. PROVA real: POST /api/collections/users/auth-with-password duas vezes —
//      senha correta (espera 200 + token) e senha errada (espera 400).
//   3. Lê o registro e devolve vínculo com o tenant e role.
//
routerAdd('GET', '/backend/v1/admin-seed-check', (e) => {
  const out = {}
  const ADMIN_EMAIL = 'admin@gestorxui.local'
  const TENANT_SLUG = 'gestorxui'

  const pbUrl = ($os.getenv('PB_INSTANCE_URL') || '').replace(/\/$/, '')
  const superToken = $os.getenv('PB_SUPERUSER_TOKEN') || ''
  out.pbUrlConfigured = !!pbUrl
  out.superTokenConfigured = !!superToken

  // 1) a conta já existe?
  let createdPassword = ''
  let existing = null
  try {
    existing = $app.findAuthRecordByEmail('_pb_users_auth_', ADMIN_EMAIL)
    out.userExists = true
    out.action = 'already_exists'
  } catch (_) {
    out.userExists = false
  }

  // 2) bootstrap único: gera senha forte, cria via API do PocketBase
  if (!out.userExists) {
    if (!pbUrl || !superToken) {
      out.action = 'skipped_no_superuser_config'
    } else {
      createdPassword = $security.randomStringWithAlphabet(
        24,
        'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!#%&*+-=?@_',
      )
      let tenantId = ''
      try {
        const tenant = $app.findFirstRecordByFilter('tenants', "tenant_id='" + TENANT_SLUG + "'")
        tenantId = tenant.id
      } catch (terr) {
        out.tenantLookupErr = String(terr).slice(0, 200)
      }
      out.tenantIdResolved = !!tenantId

      try {
        const res = $http.send({
          method: 'POST',
          url: pbUrl + '/api/collections/users/records',
          headers: {
            'Content-Type': 'application/json',
            Authorization: superToken,
          },
          body: JSON.stringify({
            email: ADMIN_EMAIL,
            password: createdPassword,
            passwordConfirm: createdPassword,
            name: 'Administração',
            role: 'admin',
            tenant_id: tenantId || TENANT_SLUG,
            credits: 0,
            verified: true,
          }),
          timeout: 30,
        })
        out.seedStatusCode = res.statusCode
        out.userExists = res.statusCode === 200
        if (!out.userExists) out.seedErr = String(res.raw || '').slice(0, 300)
      } catch (err) {
        out.seedErr = String(err).slice(0, 300)
      }
      out.action = out.userExists ? 'created' : 'create_failed'
    }
  }

  // 3) PROVA REAL do login (só quando a senha está em mãos neste run)
  const proofPassword = createdPassword // fora do run de criação fica vazio
  if (out.userExists && pbUrl && proofPassword) {
    try {
      const ok = $http.send({
        method: 'POST',
        url: pbUrl + '/api/collections/users/auth-with-password',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ identity: ADMIN_EMAIL, password: proofPassword }),
        timeout: 30,
      })
      out.loginStatusCode = ok.statusCode
      out.loginTokenReturned = !!(ok.json && ok.json.token)
      out.loginUserId = ok.json && ok.json.record ? ok.json.record.id : ''
      out.loginUserRole = ok.json && ok.json.record ? ok.json.record.role : ''
    } catch (err) {
      out.loginErr = String(err).slice(0, 200)
    }
    try {
      const bad = $http.send({
        method: 'POST',
        url: pbUrl + '/api/collections/users/auth-with-password',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ identity: ADMIN_EMAIL, password: 'senha-errada-propositada' }),
        timeout: 30,
      })
      out.loginBadStatusCode = bad.statusCode
    } catch (err) {
      // 400 chega aqui como erro HTTP: é o resultado ESPERADO.
      out.loginBadStatusCode = err && err.response ? err.response.code || 400 : 400
      out.loginBadExpected = String(err).indexOf('400') >= 0
    }
  }

  // 4) vínculo com o tenant + role (leitura direta, sem dados sensíveis)
  try {
    const rec = $app.findAuthRecordByEmail('_pb_users_auth_', ADMIN_EMAIL)
    out.userRole = rec.getString('role')
    out.userTenant = rec.getString('tenant_id')
    out.userVerified = rec.getBool('verified')
    try {
      const t = $app.findFirstRecordByFilter(
        'tenants',
        "tenant_id='" + rec.getString('tenant_id') + "'",
      )
      out.tenantMatch = t.getString('tenant_id') === rec.getString('tenant_id')
      out.tenantName = t.getString('name')
    } catch (terr2) {
      out.tenantMatch = false
    }
  } catch (_) {
    out.readBackErr = 'user not readable'
  }

  // A senha é devolvida APENAS no run em que a conta foi criada (bootstrap
  // único). Chamadas seguintes: userExists=true e nenhum campo de senha.
  if (createdPassword && out.userExists) {
    out.temporaryPassword = createdPassword
  }

  e.json(200, out)
})
