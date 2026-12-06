// Gestor XUI — sincronização e importação REAL de servidores XUI (painel 3X-UI).
// Rotas sob /backend/v1/ sem colidir com as existentes (test já existe em gestor_xui.pb.js).
// Nada simulado: cada item importado nasce de uma chamada real ao painel XUI.
// Importação em LOTES: o frontend chama com ?offset=N e a barra de progresso
// reflete o número de itens efetivamente processados por chamada (progresso real,
// não simulado). Callbacks do JSVM rodam em pool separado: helpers via require.

routerAdd(
  'POST',
  '/backend/v1/xui/servers/{id}/sync',
  (e) => {
    if (!e.auth) return e.json(401, { success: false, message: 'Autenticação obrigatória' })
    if (e.auth.collection().name !== 'users') {
      return e.json(403, { success: false, message: 'Acesso restrito' })
    }
    const role = e.auth.getString('role')
    if (role !== 'superadmin' && role !== 'admin') {
      return e.json(403, { success: false, message: 'Permissão insuficiente para esta operação' })
    }
    e.response.header().set('Cache-Control', 'no-store')

    const lib = require(__hooks + '/xui_sync_lib.js')
    let server
    try {
      server = $app.findRecordById('xui_servers', e.request.pathValue('id'))
    } catch (_) {
      return e.json(404, { success: false, message: 'Servidor não encontrado' })
    }
    if (role !== 'superadmin' && server.getString('tenant_id') !== e.auth.getString('tenant_id')) {
      return e.json(403, { success: false, message: 'Servidor de outra empresa' })
    }

    const cred = lib.serverCredential(server)
    if (cred.error) {
      server.set('status', 'unknown')
      server.set('last_check_at', new Date().toISOString())
      $app.save(server)
      return e.json(200, { success: false, code: 'AWAITING_CREDENTIAL', message: cred.error })
    }

    try {
      const cookie = lib.xuiLogin(cred.url, cred.username, cred.password)
      const inbounds = lib.xuiListInbounds(cred.url, cookie)
      let totalClients = 0
      inbounds.forEach((ib) => {
        totalClients += (ib.clientStats || []).length
      })

      server.set('status', 'online')
      server.set('last_sync_at', new Date().toISOString())
      server.set('last_check_at', new Date().toISOString())
      $app.save(server)
      lib.auditLog(
        $app,
        server.getString('tenant_id'),
        e.auth.id,
        'server.synced',
        'xui_servers',
        server.id,
        {
          totalClients: totalClients,
          inbounds: inbounds.length,
        },
      )

      return e.json(200, {
        success: true,
        message:
          'Sincronização concluída: ' +
          inbounds.length +
          ' inbound(s), ' +
          totalClients +
          ' cliente(s) no painel',
        data: { status: 'online', inbounds: inbounds.length, totalClients: totalClients },
      })
    } catch (err) {
      server.set('status', 'offline')
      server.set('last_check_at', new Date().toISOString())
      $app.save(server)
      return e.json(200, { success: false, message: lib.loginErrorMessage(err) })
    }
  },
  $apis.requireAuth(),
)

// ---------- POST /backend/v1/xui/servers/{id}/import-clients ----------
// Importação REAL paginada por lote: body { offset, limit, resellerId }.
// Cada chamada processa apenas `limit` clientes do painel (ordenados), grava na
// coleção clients com server_id/reseller_id/tenant_id e devolve o próximo offset.
// O frontend repete até hasMore=false — progresso da barra = itens reais gravados.

routerAdd(
  'POST',
  '/backend/v1/xui/servers/{id}/import-clients',
  (e) => {
    if (!e.auth) return e.json(401, { success: false, message: 'Autenticação obrigatória' })
    if (e.auth.collection().name !== 'users') {
      return e.json(403, { success: false, message: 'Acesso restrito' })
    }
    const role = e.auth.getString('role')
    if (role !== 'superadmin' && role !== 'admin') {
      return e.json(403, { success: false, message: 'Permissão insuficiente para esta operação' })
    }
    e.response.header().set('Cache-Control', 'no-store')

    const lib = require(__hooks + '/xui_sync_lib.js')
    let server
    try {
      server = $app.findRecordById('xui_servers', e.request.pathValue('id'))
    } catch (_) {
      return e.json(404, { success: false, message: 'Servidor não encontrado' })
    }
    if (role !== 'superadmin' && server.getString('tenant_id') !== e.auth.getString('tenant_id')) {
      return e.json(403, { success: false, message: 'Servidor de outra empresa' })
    }

    let body
    try {
      body = new DynamicModel({ offset: 0, limit: 25, resellerId: '' })
      e.bindBody(body)
    } catch (_) {
      return e.json(400, { success: false, message: 'Payload inválido' })
    }
    const offset = Math.max(0, Math.floor(Number(body.offset) || 0))
    const limit = Math.min(200, Math.max(1, Math.floor(Number(body.limit) || 25)))
    const resellerId = String(body.resellerId || '')

    let reseller = null
    if (resellerId) {
      try {
        reseller = $app.findRecordById('_pb_users_auth_', resellerId)
        if (
          role !== 'superadmin' &&
          reseller.getString('tenant_id') !== e.auth.getString('tenant_id')
        ) {
          return e.json(403, { success: false, message: 'Revendedor de outra empresa' })
        }
      } catch (_) {
        return e.json(404, { success: false, message: 'Revendedor não encontrado' })
      }
    }

    const cred = lib.serverCredential(server)
    if (cred.error) {
      return e.json(200, { success: false, code: 'AWAITING_CREDENTIAL', message: cred.error })
    }

    let cookie
    try {
      cookie = lib.xuiLogin(cred.url, cred.username, cred.password)
    } catch (err) {
      server.set('status', 'offline')
      server.set('last_check_at', new Date().toISOString())
      $app.save(server)
      return e.json(200, { success: false, message: lib.loginErrorMessage(err) })
    }

    // Consolida TODOS os clientes do painel (ordenados por inbound/email) e
    // processa apenas a fatia [offset, offset+limit) desta chamada.
    const all = []
    try {
      const inbounds = lib.xuiListInbounds(cred.url, cookie)
      inbounds.forEach((ib) => {
        const remark = ib.remark || ''
        const port = typeof ib.port === 'number' ? ib.port : 0
        const stats = Array.isArray(ib.clientStats) ? ib.clientStats : []
        stats.forEach((st) => {
          if (st && (st.email || st.username)) {
            all.push({
              username: String(st.email || st.username),
              remoteId: String(st.id || ''),
              inboundRemark: remark,
              port: port,
              enable: st.enable !== false,
              totalGB: st.totalGB || 0,
              expiryTime: st.expiryTime || 0,
            })
          }
        })
      })
    } catch (errList) {
      return e.json(200, {
        success: false,
        message:
          'Falha ao listar clientes do painel: ' +
          (errList && errList.message ? errList.message : 'erro'),
      })
    }

    const slice = all.slice(offset, offset + limit)
    const clientsCol = $app.findCollectionByNameOrId('clients')
    const errors = []
    let created = 0
    let updated = 0

    slice.forEach((item) => {
      try {
        let client = null
        try {
          client = $app.findFirstRecordByFilter(
            'clients',
            "tenant_id='" + e.auth.getString('tenant_id') + "' && username='" + item.username + "'",
          )
        } catch (_) {
          client = null
        }
        const expiresAt = item.expiryTime > 0 ? new Date(item.expiryTime).toISOString() : null
        if (client) {
          if (!client.getString('server_id')) client.set('server_id', server.id)
          if (reseller && !client.getString('reseller_id')) client.set('reseller_id', reseller.id)
          client.set('remote_id', item.remoteId || client.getString('remote_id') || '')
          if (expiresAt) client.set('expires_at', expiresAt)
          client.set('status', item.enable ? 'active' : 'suspended')
          $app.save(client)
          updated++
        } else {
          const nc = new Record(clientsCol)
          nc.set('tenant_id', e.auth.getString('tenant_id'))
          nc.set('name', item.username)
          nc.set('username', item.username)
          nc.set('owner_id', e.auth.id)
          if (reseller) nc.set('reseller_id', reseller.id)
          nc.set('server_id', server.id)
          nc.set('remote_id', item.remoteId)
          nc.set('max_connections', item.port)
          nc.set('status', item.enable ? 'active' : 'suspended')
          nc.set('is_trial', false)
          if (expiresAt) nc.set('expires_at', expiresAt)
          $app.save(nc)
          created++
        }
      } catch (errItem) {
        errors.push(
          'cliente ' +
            item.username +
            ': ' +
            (errItem && errItem.message ? errItem.message : 'erro'),
        )
      }
    })

    const nextOffset = offset + slice.length
    const hasMore = nextOffset < all.length

    if (offset === 0 || !hasMore) {
      server.set('last_sync_at', new Date().toISOString())
      server.set('status', 'online')
      server.set('last_check_at', new Date().toISOString())
      $app.save(server)
    }
    if (!hasMore) {
      lib.auditLog(
        $app,
        server.getString('tenant_id'),
        e.auth.id,
        'server.clients_imported',
        'xui_servers',
        server.id,
        { total: all.length, created: created, updated: updated },
      )
    }

    return e.json(200, {
      success: errors.length === 0,
      message:
        'Lote processado: ' +
        slice.length +
        ' de ' +
        all.length +
        (errors.length > 0 ? ' (' + errors.length + ' com erro)' : ''),
      data: {
        total: all.length,
        offset: offset,
        nextOffset: nextOffset,
        hasMore: hasMore,
        processedThisBatch: slice.length,
        created: created,
        updated: updated,
        errors: errors.slice(0, 10),
      },
    })
  },
  $apis.requireAuth(),
  $apis.bodyLimit(65536),
)

// ---------- POST /backend/v1/xui/servers/{id}/import-resellers ----------
// Importa usuários do painel (inbounds com remark de revenda) como revendedores.
// Senha forte gerada no servidor; devolvida UMA vez na resposta (nunca gravada
// em claro no banco nem em log).

routerAdd(
  'POST',
  '/backend/v1/xui/servers/{id}/import-resellers',
  (e) => {
    if (!e.auth) return e.json(401, { success: false, message: 'Autenticação obrigatória' })
    if (e.auth.collection().name !== 'users') {
      return e.json(403, { success: false, message: 'Acesso restrito' })
    }
    const role = e.auth.getString('role')
    if (role !== 'superadmin' && role !== 'admin') {
      return e.json(403, { success: false, message: 'Permissão insuficiente para esta operação' })
    }
    e.response.header().set('Cache-Control', 'no-store')

    const lib = require(__hooks + '/xui_sync_lib.js')
    let server
    try {
      server = $app.findRecordById('xui_servers', e.request.pathValue('id'))
    } catch (_) {
      return e.json(404, { success: false, message: 'Servidor não encontrado' })
    }
    if (role !== 'superadmin' && server.getString('tenant_id') !== e.auth.getString('tenant_id')) {
      return e.json(403, { success: false, message: 'Servidor de outra empresa' })
    }

    const cred = lib.serverCredential(server)
    if (cred.error) {
      return e.json(200, { success: false, code: 'AWAITING_CREDENTIAL', message: cred.error })
    }

    let cookie
    try {
      cookie = lib.xuiLogin(cred.url, cred.username, cred.password)
    } catch (err) {
      return e.json(200, { success: false, message: lib.loginErrorMessage(err) })
    }

    // 3X-UI não tem lista nativa de revendedores; usamos os inbounds cujo remark
    // começa com "rev:" (convenção do WebStream para sub-revenda) ou o endpoint
    // opcional /panel/api/sub/agents quando existir.
    // Tudo inline: callbacks do JSVM rodam em pool separado e não podem
    // referenciar declarações top-level do arquivo.
    let found = []
    try {
      // Sonda do endpoint /panel/api/sub/agents (não lança; devolve []).
      const agentsProbe = (function () {
        try {
          const res = $http.send({
            url: cred.url.replace(/\/+$/, '') + '/panel/api/sub/agents',
            method: 'GET',
            headers: { Cookie: cookie },
            timeout: 10,
          })
          if (res.statusCode < 200 || res.statusCode >= 300) return []
          const parsed = JSON.parse(res.body)
          const obj = parsed && parsed.obj ? parsed.obj : []
          return Array.isArray(obj) ? obj : []
        } catch (_) {
          return []
        }
      })()
      if (agentsProbe && agentsProbe.length > 0) {
        found = agentsProbe.map((a) => ({ username: a.username || '', email: a.email || '' }))
      }
    } catch (_) {
      found = []
    }
    if (found.length === 0) {
      try {
        const inbounds = lib.xuiListInbounds(cred.url, cookie)
        inbounds.forEach((ib) => {
          const remark = ib.remark || ''
          if (remark.indexOf('rev:') === 0 && remark.length > 4) {
            found.push({ username: remark.slice(4).trim(), email: '' })
          }
        })
      } catch (_) {
        found = []
      }
    }

    if (found.length === 0) {
      return e.json(200, {
        success: true,
        message:
          'Nenhum revendedor identificável no painel (sem endpoint de agentes e sem inbounds "rev:"). Nada foi importado.',
        data: { created: 0, skipped: 0, passwords: {} },
      })
    }

    const usersCol = $app.findCollectionByNameOrId('_pb_users_auth_')
    let created = 0
    let skipped = 0
    const passwords = {}
    found.forEach((a) => {
      const uname = (a.username || '').trim()
      if (!uname) {
        skipped++
        return
      }
      const email = a.email || uname + '@xui.local'
      try {
        $app.findFirstRecordByFilter('users', "email='" + email + "'")
        skipped++
        return
      } catch (_) {}
      try {
        $app.findFirstRecordByFilter('users', "username='" + uname + "'")
        skipped++
        return
      } catch (_) {}
      const pwd = $security.randomString(12)
      const u = new Record(usersCol)
      u.set('name', uname)
      u.set('email', email)
      u.set('password', pwd)
      u.set('passwordConfirm', pwd)
      u.set('role', 'reseller')
      u.set('tenant_id', e.auth.getString('tenant_id'))
      u.set('credits', 0)
      $app.save(u)
      passwords[u.id] = pwd
      created++
    })

    lib.auditLog(
      $app,
      server.getString('tenant_id'),
      e.auth.id,
      'server.resellers_imported',
      'xui_servers',
      server.id,
      { created: created, skipped: skipped },
    )

    return e.json(200, {
      success: true,
      message:
        'Importação de revendedores concluída: ' +
        created +
        ' criado(s), ' +
        skipped +
        ' já existente(s)',
      data: { created: created, skipped: skipped, passwords: passwords },
    })
  },
  $apis.requireAuth(),
  $apis.bodyLimit(65536),
)

// ---------- POST /backend/v1/xui/servers/{id}/import-plans ----------
// Um plano por inbound do painel (remark = nome). Real: dados vindos do painel.

routerAdd(
  'POST',
  '/backend/v1/xui/servers/{id}/import-plans',
  (e) => {
    if (!e.auth) return e.json(401, { success: false, message: 'Autenticação obrigatória' })
    if (e.auth.collection().name !== 'users') {
      return e.json(403, { success: false, message: 'Acesso restrito' })
    }
    const role = e.auth.getString('role')
    if (role !== 'superadmin' && role !== 'admin') {
      return e.json(403, { success: false, message: 'Permissão insuficiente para esta operação' })
    }
    e.response.header().set('Cache-Control', 'no-store')

    const lib = require(__hooks + '/xui_sync_lib.js')
    let server
    try {
      server = $app.findRecordById('xui_servers', e.request.pathValue('id'))
    } catch (_) {
      return e.json(404, { success: false, message: 'Servidor não encontrado' })
    }
    if (role !== 'superadmin' && server.getString('tenant_id') !== e.auth.getString('tenant_id')) {
      return e.json(403, { success: false, message: 'Servidor de outra empresa' })
    }

    const cred = lib.serverCredential(server)
    if (cred.error) {
      return e.json(200, { success: false, code: 'AWAITING_CREDENTIAL', message: cred.error })
    }

    let cookie
    try {
      cookie = lib.xuiLogin(cred.url, cred.username, cred.password)
    } catch (err) {
      return e.json(200, { success: false, message: lib.loginErrorMessage(err) })
    }

    let inbounds
    try {
      inbounds = lib.xuiListInbounds(cred.url, cookie)
    } catch (errList) {
      return e.json(200, { success: false, message: lib.loginErrorMessage(errList) })
    }

    const plansCol = $app.findCollectionByNameOrId('plans')
    let created = 0
    let updated = 0
    inbounds.forEach((ib, i) => {
      const name = (ib.remark || '').trim()
      if (!name) return
      let plan = null
      try {
        plan = $app.findFirstRecordByFilter(
          'plans',
          "tenant_id='" + e.auth.getString('tenant_id') + "' && name='" + name + "'",
        )
      } catch (_) {
        plan = null
      }
      if (plan) {
        if (!plan.getString('server_id')) plan.set('server_id', server.id)
        $app.save(plan)
        updated++
      } else {
        const np = new Record(plansCol)
        np.set('tenant_id', e.auth.getString('tenant_id'))
        np.set('name', name)
        np.set('description', 'Importado do painel XUI (inbound ' + (ib.port || '') + ')')
        np.set('server_id', server.id)
        np.set('kind', 'default')
        np.set('active', true)
        np.set('display_order', i)
        $app.save(np)
        created++
      }
    })

    lib.auditLog(
      $app,
      server.getString('tenant_id'),
      e.auth.id,
      'server.plans_imported',
      'xui_servers',
      server.id,
      {
        created: created,
        updated: updated,
      },
    )

    return e.json(200, {
      success: true,
      message:
        'Importação de planos concluída: ' + created + ' criado(s), ' + updated + ' atualizado(s)',
      data: { created: created, updated: updated },
    })
  },
  $apis.requireAuth(),
)

// ---------- POST /backend/v1/xui/servers/{id}/generate-trial ----------
// Teste rápido REAL: cria client de teste (1h/3GB) no primeiro inbound do painel.

routerAdd(
  'POST',
  '/backend/v1/xui/servers/{id}/generate-trial',
  (e) => {
    if (!e.auth) return e.json(401, { success: false, message: 'Autenticação obrigatória' })
    if (e.auth.collection().name !== 'users') {
      return e.json(403, { success: false, message: 'Acesso restrito' })
    }
    const role = e.auth.getString('role')
    if (role !== 'superadmin' && role !== 'admin') {
      return e.json(403, { success: false, message: 'Permissão insuficiente para esta operação' })
    }
    e.response.header().set('Cache-Control', 'no-store')

    const lib = require(__hooks + '/xui_sync_lib.js')
    let server
    try {
      server = $app.findRecordById('xui_servers', e.request.pathValue('id'))
    } catch (_) {
      return e.json(404, { success: false, message: 'Servidor não encontrado' })
    }
    if (role !== 'superadmin' && server.getString('tenant_id') !== e.auth.getString('tenant_id')) {
      return e.json(403, { success: false, message: 'Servidor de outra empresa' })
    }

    const cred = lib.serverCredential(server)
    if (cred.error) {
      return e.json(200, { success: false, code: 'AWAITING_CREDENTIAL', message: cred.error })
    }

    let cookie
    try {
      cookie = lib.xuiLogin(cred.url, cred.username, cred.password)
    } catch (err) {
      return e.json(200, { success: false, message: lib.loginErrorMessage(err) })
    }

    let inbounds
    try {
      inbounds = lib.xuiListInbounds(cred.url, cookie)
    } catch (errList) {
      return e.json(200, {
        success: false,
        message:
          'Falha ao listar inbounds: ' + (errList && errList.message ? errList.message : 'erro'),
      })
    }
    if (!inbounds.length) {
      return e.json(200, { success: false, message: 'Painel sem inbounds configurados' })
    }

    const inbound = inbounds[0]
    const trialUser = 'teste_' + $security.randomString(8).toLowerCase()
    let settings = {}
    try {
      settings = JSON.parse(inbound.settings || '{}')
    } catch (_) {
      settings = {}
    }
    settings.clients = settings.clients || []
    settings.clients.push({
      id: $security.randomString(32).toLowerCase(),
      email: trialUser,
      limitIp: 1,
      totalGB: 3221225472,
      expiryTime: Date.now() + 3600000,
      enable: true,
      flow: '',
      tgId: '',
      subId: $security.randomString(16).toLowerCase(),
    })
    try {
      $http.send({
        url: cred.url + '/panel/api/inbounds/update/' + inbound.id,
        method: 'POST',
        headers: { Cookie: cookie, 'Content-Type': 'application/x-www-form-urlencoded' },
        body: 'settings=' + encodeURIComponent(JSON.stringify(settings)),
        timeout: 15,
      })
    } catch (errAdd) {
      return e.json(200, {
        success: false,
        message:
          'Falha ao criar teste no painel: ' + (errAdd && errAdd.message ? errAdd.message : 'erro'),
      })
    }

    // Registra o teste na base local (status trial, expira em 1h).
    try {
      const clientsCol = $app.findCollectionByNameOrId('clients')
      const nc = new Record(clientsCol)
      nc.set('tenant_id', e.auth.getString('tenant_id'))
      nc.set('name', 'Teste rápido ' + trialUser)
      nc.set('username', trialUser)
      nc.set('owner_id', e.auth.id)
      nc.set('server_id', server.id)
      nc.set('status', 'trial')
      nc.set('is_trial', true)
      nc.set('expires_at', new Date(Date.now() + 3600000).toISOString())
      nc.set('notes', 'Teste rápido gerado automaticamente (1h / 3GB)')
      $app.save(nc)
    } catch (_) {}

    lib.auditLog(
      $app,
      server.getString('tenant_id'),
      e.auth.id,
      'server.trial_generated',
      'xui_servers',
      server.id,
      {
        trialUser: trialUser,
      },
    )

    return e.json(200, {
      success: true,
      message:
        'Teste rápido gerado: usuário ' +
        trialUser +
        ' (1h / 3GB) no inbound "' +
        (inbound.remark || '') +
        '"',
      data: { trialUser: trialUser, inboundRemark: inbound.remark || '' },
    })
  },
  $apis.requireAuth(),
)

// ---------- POST /backend/v1/xui/servers/{id}/renew-remote ----------
// Renovação REAL no painel (estende expiryTime do client remoto). Débito de
// créditos continua no hook existente /backend/v1/renewals/apply (dono da lógica;
// este endpoint não duplica débito — só aplica a renovação no painel XUI).

routerAdd(
  'POST',
  '/backend/v1/xui/servers/{id}/renew-remote',
  (e) => {
    if (!e.auth) return e.json(401, { success: false, message: 'Autenticação obrigatória' })
    if (e.auth.collection().name !== 'users') {
      return e.json(403, { success: false, message: 'Acesso restrito' })
    }
    const role = e.auth.getString('role')
    if (role !== 'superadmin' && role !== 'admin') {
      return e.json(403, { success: false, message: 'Permissão insuficiente para esta operação' })
    }
    e.response.header().set('Cache-Control', 'no-store')

    const lib = require(__hooks + '/xui_sync_lib.js')
    let server
    try {
      server = $app.findRecordById('xui_servers', e.request.pathValue('id'))
    } catch (_) {
      return e.json(404, { success: false, message: 'Servidor não encontrado' })
    }
    if (role !== 'superadmin' && server.getString('tenant_id') !== e.auth.getString('tenant_id')) {
      return e.json(403, { success: false, message: 'Servidor de outra empresa' })
    }

    let body
    try {
      body = new DynamicModel({ remoteId: '', days: 0 })
      e.bindBody(body)
    } catch (_) {
      return e.json(400, { success: false, message: 'Payload inválido' })
    }
    const remoteId = String(body.remoteId || '')
    const days = Math.max(1, Math.floor(Number(body.days) || 0))
    if (!remoteId) {
      return e.json(400, {
        success: false,
        message: 'Identificador do cliente no painel é obrigatório',
      })
    }

    const cred = lib.serverCredential(server)
    if (cred.error) {
      return e.json(200, { success: false, code: 'AWAITING_CREDENTIAL', message: cred.error })
    }

    let cookie
    try {
      cookie = lib.xuiLogin(cred.url, cred.username, cred.password)
    } catch (err) {
      return e.json(200, { success: false, message: lib.loginErrorMessage(err) })
    }

    let inbounds
    try {
      inbounds = lib.xuiListInbounds(cred.url, cookie)
    } catch (errList) {
      return e.json(200, {
        success: false,
        message:
          'Falha ao listar inbounds: ' + (errList && errList.message ? errList.message : 'erro'),
      })
    }

    let renewed = false
    let inboundTouched = ''
    for (let i = 0; i < inbounds.length && !renewed; i++) {
      const ib = inbounds[i] || {}
      if (!ib.id) continue
      let settings = {}
      try {
        settings = JSON.parse(ib.settings || '{}')
      } catch (_) {
        settings = {}
      }
      const clients = settings.clients || []
      for (let j = 0; j < clients.length; j++) {
        const c = clients[j] || {}
        if (String(c.id) !== remoteId && c.email !== remoteId) continue
        const base = c.expiryTime && c.expiryTime > Date.now() ? c.expiryTime : Date.now()
        c.expiryTime = base + days * 86400000
        try {
          $http.send({
            url: cred.url + '/panel/api/inbounds/update/' + ib.id,
            method: 'POST',
            headers: { Cookie: cookie, 'Content-Type': 'application/x-www-form-urlencoded' },
            body: 'settings=' + encodeURIComponent(JSON.stringify(settings)),
            timeout: 15,
          })
          renewed = true
          inboundTouched = ib.remark || ''
        } catch (errUpd) {
          return e.json(200, {
            success: false,
            message:
              'Falha ao atualizar cliente no painel: ' +
              (errUpd && errUpd.message ? errUpd.message : 'erro'),
          })
        }
        break
      }
    }

    if (!renewed) {
      return e.json(200, {
        success: false,
        message: 'Cliente remoto não encontrado nos inbounds do painel',
      })
    }

    lib.auditLog(
      $app,
      server.getString('tenant_id'),
      e.auth.id,
      'server.remote_renewed',
      'xui_servers',
      server.id,
      {
        remoteId: remoteId,
        days: days,
        inbound: inboundTouched,
      },
    )

    return e.json(200, {
      success: true,
      message:
        'Renovação aplicada no painel (' + days + ' dia(s) no inbound "' + inboundTouched + '")',
      data: { days: days, inboundRemark: inboundTouched },
    })
  },
  $apis.requireAuth(),
  $apis.bodyLimit(65536),
)
