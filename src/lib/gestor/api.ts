// Camada de acesso a dados do Gestor XUI (PocketBase).
// Nenhum dado fictício: tudo vem das coleções reais via pb.
import pb from '@/lib/pocketbase/client'
import type { RecordModel } from 'pocketbase'
import type {
  AdminSummary,
  AdminTenantView,
  AuditEntry,
  Client,
  CreditPackage,
  Invoice,
  NewClient,
  NewCreditPackage,
  NewInvoice,
  NewPlan,
  NewServer,
  NewTenant,
  NewTenantWithAdmin,
  NewUser,
  Plan,
  Renewal,
  Role,
  RoleModuleMap,
  RolePermissions,
  Server,
  Tenant,
  User,
} from './types'

export async function getMySummary(): Promise<AdminSummary> {
  const res = (await pb.send('/backend/v1/dashboard/summary', {})) as {
    data?: AdminSummary
  }
  if (res && typeof res === 'object' && 'data' in res && res.data) return res.data
  return res as unknown as AdminSummary
}

export async function listTenants(): Promise<Tenant[]> {
  return await pb.collection('tenants').getFullList({ sort: 'name' })
}

export async function createTenant(data: NewTenant): Promise<Tenant> {
  return await pb.collection('tenants').create(data)
}

export async function listUsers(): Promise<User[]> {
  return await pb.collection('users').getFullList({ sort: '-created' })
}

export async function createUser(data: NewUser): Promise<User> {
  return await pb.collection('users').create(data)
}

export async function updateUser(id: string, data: Partial<NewUser>): Promise<User> {
  return await pb.collection('users').update(id, data)
}

export async function listClients(): Promise<Client[]> {
  return await pb
    .collection('clients')
    .getFullList({ sort: '-created', expand: 'plan_id,server_id,reseller_id' })
}

export async function createClient(data: NewClient): Promise<Client> {
  return await pb.collection('clients').create(data)
}

export async function updateClient(id: string, data: Partial<NewClient>): Promise<Client> {
  return await pb.collection('clients').update(id, data)
}

export async function deleteClient(id: string): Promise<void> {
  await pb.collection('clients').delete(id)
}

export async function listServers(): Promise<Server[]> {
  return await pb.collection('xui_servers').getFullList({ sort: 'display_order,name' })
}

export async function createServer(data: NewServer): Promise<Server> {
  return await pb.collection('xui_servers').create(data)
}

export async function updateServer(id: string, data: Partial<NewServer>): Promise<Server> {
  return await pb.collection('xui_servers').update(id, data)
}

export async function deleteServer(id: string): Promise<void> {
  await pb.collection('xui_servers').delete(id)
}

export async function testServerConnection(
  id: string,
): Promise<{ success: boolean; status?: string; message: string; code?: string }> {
  return (await pb.send('/backend/v1/xui/servers/' + id + '/test', { method: 'POST' })) as {
    success: boolean
    status?: string
    message: string
    code?: string
  }
}

export async function listPlans(): Promise<Plan[]> {
  return await pb
    .collection('plans')
    .getFullList({ sort: 'display_order,name', expand: 'server_id' })
}

export async function createPlan(data: NewPlan): Promise<Plan> {
  return await pb.collection('plans').create(data)
}

export async function updatePlan(id: string, data: Partial<NewPlan>): Promise<Plan> {
  return await pb.collection('plans').update(id, data)
}

export async function deletePlan(id: string): Promise<void> {
  await pb.collection('plans').delete(id)
}

export async function listPackages(): Promise<CreditPackage[]> {
  return await pb.collection('credit_packages').getFullList({ sort: 'display_order,name' })
}

export async function createPackage(data: NewCreditPackage): Promise<CreditPackage> {
  return await pb.collection('credit_packages').create(data)
}

export async function updatePackage(
  id: string,
  data: Partial<NewCreditPackage>,
): Promise<CreditPackage> {
  return await pb.collection('credit_packages').update(id, data)
}

export async function deletePackage(id: string): Promise<void> {
  await pb.collection('credit_packages').delete(id)
}

export async function applyRenewal(
  clientId: string,
  planId: string,
): Promise<{
  success: boolean
  data?: { validUntil: string; daysAdded: number; creditsSpent: number }
  message?: string
}> {
  return (await pb.send('/backend/v1/renewals/apply', {
    method: 'POST',
    body: { clientId, planId },
  })) as {
    success: boolean
    data?: { validUntil: string; daysAdded: number; creditsSpent: number }
    message?: string
  }
}

export async function listRenewals(): Promise<Renewal[]> {
  return await pb
    .collection('renewals')
    .getFullList({ sort: '-created', expand: 'client_id,plan_id,performed_by' })
}

export async function listAudit(): Promise<AuditEntry[]> {
  return await pb.collection('audit_log').getFullList({ sort: '-created', expand: 'actor_id' })
}

export async function listNotices(): Promise<RecordModel[]> {
  return await pb.collection('notices').getFullList({ sort: '-created' })
}

export async function createNotice(data: {
  tenant_id: string
  title: string
  body?: string
  kind?: string
}): Promise<RecordModel> {
  return await pb.collection('notices').create(data)
}

// ─── Financeiro (coleção invoices, migração 0003) ────────────────────────────

export async function listInvoices(): Promise<Invoice[]> {
  return await pb
    .collection('invoices')
    .getFullList({ sort: '-created', expand: 'client_id,created_by' })
}

export async function createInvoice(data: NewInvoice): Promise<Invoice> {
  return (await pb.send('/backend/v1/finance/invoices', {
    method: 'POST',
    body: data,
  })) as Invoice
}

/** Baixa de pagamento: status real via hook (audita a ação). */
export async function payInvoice(id: string): Promise<Invoice> {
  return (await pb.send('/backend/v1/finance/invoices/' + id + '/pay', {
    method: 'POST',
  })) as Invoice
}

export async function cancelInvoice(id: string): Promise<Invoice> {
  return (await pb.send('/backend/v1/finance/invoices/' + id + '/cancel', {
    method: 'POST',
  })) as Invoice
}

// ─── Permissões granulares (coleção role_permissions) ────────────────────────

export async function listRolePermissions(): Promise<RolePermissions[]> {
  return (await pb.send('/backend/v1/roles/permissions', { method: 'GET' })) as RolePermissions[]
}

export async function saveRolePermissions(
  role: Role,
  permissions: RoleModuleMap,
): Promise<RolePermissions> {
  return (await pb.send('/backend/v1/roles/permissions', {
    method: 'PUT',
    body: { role, permissions },
  })) as RolePermissions
}

// ─── Superadmin: visão multiempresa + cadastro automático de empresa ─────────

export async function listAllTenants(): Promise<AdminTenantView[]> {
  const res = (await pb.send('/backend/v1/superadmin/tenants', { method: 'GET' })) as {
    data?: AdminTenantView[]
  }
  if (res && typeof res === 'object' && 'data' in res && Array.isArray(res.data)) return res.data
  return (res as unknown as AdminTenantView[]) ?? []
}

export async function createTenantWithAdmin(
  data: NewTenantWithAdmin,
): Promise<{ tenant: Tenant; admin: User }> {
  return (await pb.send('/backend/v1/superadmin/tenants', {
    method: 'POST',
    body: data,
  })) as unknown as { tenant: Tenant; admin: User }
}

export async function toggleTenantActive(id: string, active: boolean): Promise<Tenant> {
  return (await pb.send('/backend/v1/superadmin/tenants/' + id + '/active', {
    method: 'PUT',
    body: { active },
  })) as unknown as Tenant
}

// ─── Personalização do tenant (aplicada no layout) ───────────────────────────

export async function updateTenantBranding(
  id: string,
  data: { name?: string; primary_color?: string; logo_url?: string },
): Promise<Tenant> {
  return (await pb.send('/backend/v1/tenant/branding', {
    method: 'PUT',
    body: data,
  })) as unknown as Tenant
}
