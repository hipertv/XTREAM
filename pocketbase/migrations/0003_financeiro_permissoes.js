// Migração 0003 — Gestor XUI v0.0.4: financeiro (cobranças) + permissões granulares.
// PRÉ-REQUISITO: migração 0002 aplicada (cria tenants/clients/xui_servers/plans/
// credit_packages/renewals/audit_log e o campo hidden `role` em users).
// Expansão aditiva: não altera as regras definidas em 0001/0002 exceto onde a
// gestão de papéis exige (users.updateRule passa a permitir admin da mesma
// empresa editar perfis da equipe — papéis/créditos continuam ocultos e só
// mudam pela rota /backend/v1/users/{id}/role, que audita).
migrate(
  (app) => {
    // ---------- cobranças / faturas ----------
    let invoices
    try {
      invoices = app.findCollectionByNameOrId('invoices')
    } catch (_) {
      invoices = new Collection({
        name: 'invoices',
        type: 'base',
        listRule:
          '@request.auth.id != "" && (@request.auth.role = "superadmin" || tenant_id = @request.auth.tenant_id)',
        viewRule:
          '@request.auth.id != "" && (@request.auth.role = "superadmin" || tenant_id = @request.auth.tenant_id)',
        // Criação/edição por admin/superadmin da própria empresa (validado também no hook).
        createRule:
          '@request.auth.id != "" && tenant_id = @request.auth.tenant_id && (@request.auth.role = "admin" || @request.auth.role = "superadmin")',
        updateRule:
          '@request.auth.id != "" && tenant_id = @request.auth.tenant_id && (@request.auth.role = "admin" || @request.auth.role = "superadmin")',
        deleteRule:
          '@request.auth.id != "" && tenant_id = @request.auth.tenant_id && (@request.auth.role = "admin" || @request.auth.role = "superadmin")',
      })
      invoices.fields.add(new TextField({ name: 'tenant_id', required: true }))
      invoices.fields.add(
        new RelationField({ name: 'client_id', maxSelect: 1, collectionId: 'clients' }),
      )
      invoices.fields.add(
        new RelationField({ name: 'renewal_id', maxSelect: 1, collectionId: 'renewals' }),
      )
      invoices.fields.add(new TextField({ name: 'description' }))
      invoices.fields.add(new NumberField({ name: 'amount', onlyInt: false }))
      invoices.fields.add(
        new SelectField({
          name: 'status',
          maxSelect: 1,
          values: ['pending', 'paid', 'overdue', 'canceled'],
        }),
      )
      invoices.fields.add(new DateField({ name: 'due_date' }))
      invoices.fields.add(new DateField({ name: 'paid_at' }))
      invoices.fields.add(new TextField({ name: 'notes' }))
      invoices.fields.add(
        new RelationField({ name: 'created_by', maxSelect: 1, collectionId: 'users' }),
      )
      invoices.fields.add(new AutodateField({ name: 'created', onCreate: true }))
      invoices.fields.add(new AutodateField({ name: 'updated', onCreate: true, onUpdate: true }))
      invoices.indexes = [
        'CREATE INDEX `idx_invoices_tenant` ON `invoices` (`tenant_id`)',
        'CREATE INDEX `idx_invoices_status` ON `invoices` (`status`)',
        'CREATE INDEX `idx_invoices_due` ON `invoices` (`due_date`)',
      ]
      app.save(invoices)
    }

    // ---------- tenants: dados da empresa para a tela Configurações ----------
    const tenants = app.findCollectionByNameOrId('tenants')
    const ensureTenantField = (field) => {
      let existing = null
      try {
        existing = tenants.fields.getByName(field.name)
      } catch (_) {
        existing = null
      }
      if (!existing) tenants.fields.add(field)
    }
    ensureTenantField(new TextField({ name: 'document' }))
    ensureTenantField(new TextField({ name: 'phone' }))
    ensureTenantField(new TextField({ name: 'address' }))
    ensureTenantField(new TextField({ name: 'billing_email' }))
    app.save(tenants)

    // ---------- users: admin da mesma empresa edita perfis da equipe ----------
    const users = app.findCollectionByNameOrId('_pb_users_auth_')
    users.updateRule =
      '@request.auth.id != "" && (id = @request.auth.id || ((@request.auth.role = "admin" || @request.auth.role = "superadmin") && tenant_id = @request.auth.tenant_id))'
    app.save(users)
  },
  (app) => {
    // Rollback: remove cobranças, devolve campos de tenants e regra de users.
    try {
      app.delete(app.findCollectionByNameOrId('invoices'))
    } catch (_) {}
    try {
      const tenants = app.findCollectionByNameOrId('tenants')
      for (const f of ['document', 'phone', 'address', 'billing_email']) {
        try {
          tenants.fields.removeByName(f)
        } catch (_) {}
      }
      app.save(tenants)
    } catch (_) {}
    try {
      const users = app.findCollectionByNameOrId('_pb_users_auth_')
      users.updateRule = '@request.auth.id != "" && id = @request.auth.id'
      app.save(users)
    } catch (_) {}
  },
)
