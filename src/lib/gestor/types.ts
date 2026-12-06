// Tipos de domínio do Gestor XUI — espelham os nomes de campo das coleções
// PocketBase criadas na migração 0002 (snake_case, como chegam do banco).

export type Role = 'superadmin' | 'admin' | 'reseller' | 'support' | ''

/** Registro autenticado da coleção users. */
export interface UserProfile {
  id: string
  email: string
  name: string
  role: Role
  tenant_id: string
  credits: number
  credit_limit: number
  whatsapp: string
  telegram: string
}

export type User = UserProfile

export interface Tenant {
  id: string
  tenant_id: string
  name: string
  owner_name: string
  owner_email: string
  active: boolean
  subdomain: string
  custom_domain: string
  primary_color: string
  logo_url: string
}

export type NewTenant = Partial<Omit<Tenant, 'id'>>

export interface XuiServer {
  id: string
  tenant_id: string
  name: string
  api_url: string
  api_type: string
  master_username: string
  status: 'online' | 'offline' | 'checking' | 'unknown'
  commercial_status: 'active' | 'inactive' | 'hidden'
  enabled: boolean
  auto_sync_enabled: boolean
  display_order: number
  timezone: string
  group_name: string
  primary_dns: string
  random_dns: string
  trial_template: string
  template_language: string
  last_sync_at: string
  last_check_at: string
}

export type Server = XuiServer

export type NewServer = Partial<Omit<XuiServer, 'id'>> & {
  api_key?: string
  master_password?: string
}

export interface Plan {
  id: string
  tenant_id: string
  name: string
  description: string
  duration_days: number
  price: number
  reseller_price: number
  kind: 'default' | 'trial' | 'monthly'
  connections: string
  active: boolean
  display_order: number
  server_id: string
  expand?: { server_id?: XuiServer }
}

export type NewPlan = Partial<Omit<Plan, 'id' | 'expand'>>

export interface CreditPackage {
  id: string
  tenant_id: string
  name: string
  credits: number
  price: number
  active: boolean
  display_order: number
}

export type NewCreditPackage = Partial<Omit<CreditPackage, 'id'>>

export interface Client {
  id: string
  tenant_id: string
  name: string
  username: string
  whatsapp: string
  email: string
  telegram: string
  price: number
  expires_at: string
  status: 'active' | 'expired' | 'suspended' | 'trial'
  is_trial: boolean
  max_connections: number
  notes: string
  owner_id: string
  reseller_id: string
  server_id: string
  plan_id: string
  remote_id: string
  expand?: { plan_id?: Plan; server_id?: XuiServer; reseller_id?: UserProfile }
}

export type NewClient = Partial<Omit<Client, 'id' | 'expand'>> & { password?: string }

export interface Renewal {
  id: string
  tenant_id: string
  client_id: string
  plan_id: string
  performed_by: string
  credits_spent: number
  days_added: number
  valid_until: string
  status: 'applied' | 'failed'
  notes: string
  created: string
  expand?: { client_id?: Client; plan_id?: Plan; performed_by?: UserProfile }
}

export interface AuditEntry {
  id: string
  tenant_id: string
  actor_id: string
  action: string
  entity: string
  entity_id: string
  details: Record<string, unknown>
  ip: string
  created: string
  expand?: { actor_id?: UserProfile }
}

/** Resumo do dashboard — valores reais calculados pelo hook /backend/v1/dashboard/summary. */
export interface DashboardSummary {
  clients: number
  clients_active: number
  clients_expired: number
  resellers: number
  servers: number
  servers_online: number
  plans: number
  packages: number
  renewals: number
  revenue: number
  expiring_soon: number
  tenant_name: string
}

export type AdminSummary = DashboardSummary
