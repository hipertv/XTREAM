//
// Gestor XUI — diagnóstico + seed do admin (homologação).
//
// Por que existe: as migrações 0004/0006/0007/0008/0009 nunca enxergaram o
// secret ADMIN_SEED_PASSWORD dentro do processo de migração — a coleção users
// ficou vazia e todo login falhava com 400 "Failed to authenticate".
// Esta rota GET informa (sem expor nenhum valor de secret):
//   - se o secret é visível via $secrets e/ou $os.getenv (apenas booleano/comprimento);
//   - se a conta admin@gestorxui.local existe;
//   - e, se NÃO existir e a senha estiver disponível, cria a conta na hora
//     (idempotente: se já existe, nada é alterado).
// A senha NUNCA é devolvida na resposta — apenas comprimentos/booleanos.
// A rota é somente de homologação; nenhuma operação destrutiva.
//
routerAdd('GET', '/backend/v1/admin-seed-check', (e) => {
  const out = {}

  // 1) visibilidade do secret nas duas fontes possíveis
  let viaSecrets = ''
  try {
    if ($secrets.has('ADMIN_SEED_PASSWORD')) {
      viaSecrets = $secrets.get('ADMIN_SEED_PASSWORD') || ''
    }
    out.secretsAvailable = true
  } catch (err) {
    out.secretsAvailable = false
    out.secretsErr = String(err)
  }
  let viaOs = ''
  try {
    viaOs = $os.getenv('ADMIN_SEED_PASSWORD') || ''
    out.osAvailable = true
  } catch (err) {
    out.osAvailable = false
    out.osErr = String(err)
  }
  out.secretLenViaSecrets = String(viaSecrets).length
  out.secretLenViaOs = String(viaOs).length

  // 2) a conta já existe?
  let existing = null
  try {
    existing = $app.findAuthRecordByEmail('_pb_users_auth_', 'admin@gestorxui.local')
    out.userExists = true
  } catch (_) {
    out.userExists = false
  }

  // 3) seed sob demanda (idempotente, aditivo, sem operação destrutiva)
  if (!existing) {
    const password = viaSecrets || viaOs
    if (!password) {
      out.action = 'skipped_no_secret'
    } else if (String(password).length < 8) {
      out.action = 'skipped_short_password'
    } else {
      try {
        let tenantId = ''
        try {
          const tenant = $app.findFirstRecordByFilter('tenants', "tenant_id='gestorxui'")
          tenantId = tenant.id
        } catch (terr) {
          out.tenantLookupErr = String(terr)
        }
        const users = $app.findCollectionByNameOrId('_pb_users_auth_')
        const record = new Record(users)
        record.setEmail('admin@gestorxui.local')
        record.setPassword(password) // hash bcrypt padrão PocketBase
        record.setVerified(true)
        record.set('name', 'Administração')
        record.set('role', 'admin')
        record.set('tenant_id', tenantId || 'gestorxui')
        record.set('credits', 0)
        $app.save(record)
        out.action = 'created'
        out.tenantIdUsed = tenantId || 'gestorxui'
      } catch (err) {
        out.action = 'create_failed'
        out.createErr = String(err)
      }
    }
  } else {
    out.action = 'already_exists'
    out.userId = existing.id
    out.userRole = existing.getString('role')
    out.userTenant = existing.getString('tenant_id')
  }

  e.json(200, out)
})
