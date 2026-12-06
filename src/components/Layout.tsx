// Layout autenticado: navegação lateral (preto/grafite/dourado) + botão sair.
import { NavLink, Outlet, useNavigate } from 'react-router-dom'
import { Button } from '@/components/ui/button'
import { Badge } from '@/components/ui/badge'
import { useSession } from '@/lib/gestor/session'
import { formatCurrency } from '@/lib/gestor/format'
import {
  LayoutDashboard,
  Users,
  UserCog,
  Server,
  Ticket,
  Plug,
  ScrollText,
  LogOut,
} from 'lucide-react'

const nav = [
  { to: '/', label: 'Dashboard', icon: LayoutDashboard, end: true },
  { to: '/clientes', label: 'Clientes', icon: Users },
  { to: '/revendedores', label: 'Revendedores', icon: UserCog },
  { to: '/servidores', label: 'Servidores XUI', icon: Server },
  { to: '/planos', label: 'Planos e pacotes', icon: Ticket },
  { to: '/integracoes', label: 'Integrações', icon: Plug },
  { to: '/auditoria', label: 'Auditoria', icon: ScrollText },
]

const Layout = () => {
  const { user, logout } = useSession()
  const navigate = useNavigate()

  const onLogout = async () => {
    await logout()
    navigate('/login')
  }

  return (
    <div className="min-h-dvh flex bg-background">
      <a
        href="#conteudo"
        className="sr-only focus:not-sr-only focus:absolute focus:z-50 focus:top-2 focus:left-2 focus:bg-background focus:px-3 focus:py-2 focus:rounded"
      >
        Ir para o conteúdo
      </a>
      <aside className="hidden md:flex w-60 flex-col border-r border-border bg-sidebar">
        <div className="p-5">
          <span className="text-xl font-bold text-gold-gradient">GESTOR XUI</span>
        </div>
        <nav aria-label="Navegação principal" className="flex-1 px-3 space-y-1">
          {nav.map((item) => (
            <NavLink
              key={item.to}
              to={item.to}
              end={item.end}
              className={({ isActive }) =>
                'flex items-center gap-3 rounded-md px-3 py-2 text-sm transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring ' +
                (isActive
                  ? 'bg-primary/10 text-primary font-medium'
                  : 'text-muted-foreground hover:bg-accent hover:text-foreground')
              }
            >
              <item.icon className="h-4 w-4" aria-hidden />
              {item.label}
            </NavLink>
          ))}
        </nav>
        <div className="p-4 border-t border-border text-xs text-muted-foreground">
          <p className="font-medium text-foreground">{user?.name || user?.email}</p>
          <p className="mt-1">Papel: {user?.role || '—'}</p>
          {user?.role === 'reseller' && <p>Créditos: {user?.credits ?? 0}</p>}
        </div>
      </aside>

      <div className="flex-1 flex flex-col">
        <header className="sticky top-0 z-40 border-b border-border bg-background/95 backdrop-blur">
          <div className="flex h-14 items-center justify-between px-4">
            <div className="flex items-center gap-3 md:hidden">
              <span className="text-lg font-bold text-gold-gradient">GESTOR XUI</span>
            </div>
            <div className="hidden md:block">
              {user?.role === 'reseller' && (
                <Badge variant="outline" className="text-primary">
                  Créditos: {user?.credits ?? 0} (
                  {formatCurrency(0)
                    .replace(/[\d.,]/g, '')
                    .trim()}
                  BRL)
                </Badge>
              )}
            </div>
            <Button variant="outline" size="sm" onClick={onLogout} aria-label="Sair da conta">
              <LogOut className="h-4 w-4 mr-2" aria-hidden /> Sair
            </Button>
          </div>
        </header>
        <main id="conteudo" className="flex-1 p-4 md:p-6">
          <Outlet />
        </main>
      </div>
    </div>
  )
}

export default Layout
