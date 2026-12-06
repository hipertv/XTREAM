// Servidores XUI: cadastro, teste de conexão real (hook /backend/v1/xui/servers/:id/test), sincronização.
import { useEffect, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Badge } from '@/components/ui/badge'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from '@/components/ui/table'
import { useToast } from '@/hooks/use-toast'
import { getErrorMessage } from '@/lib/pocketbase/errors'
import {
  createServer,
  deleteServer,
  listServers,
  testServerConnection,
  updateServer,
} from '@/lib/gestor/api'
import { useSession } from '@/lib/gestor/session'
import { formatDateTime } from '@/lib/gestor/format'
import type { NewServer, Server } from '@/lib/gestor/types'
import { Pencil, Plus, PlugZap, RefreshCw, Trash2 } from 'lucide-react'

const emptyForm = {
  name: '',
  base_url: '',
  username: '',
  password: '',
  status: 'unknown',
  display_order: 0,
}

const Servers = () => {
  const { user } = useSession()
  const { toast } = useToast()
  const [rows, setRows] = useState<Server[]>([])
  const [loading, setLoading] = useState(true)
  const [dialogOpen, setDialogOpen] = useState(false)
  const [editing, setEditing] = useState<Server | null>(null)
  const [form, setForm] = useState(emptyForm)
  const [busy, setBusy] = useState(false)
  const [testingId, setTestingId] = useState<string | null>(null)
  const [deleting, setDeleting] = useState<Server | null>(null)

  const load = async () => {
    setLoading(true)
    try {
      setRows(await listServers())
    } catch (err) {
      toast({
        title: 'Erro ao carregar servidores',
        description: getErrorMessage(err),
        variant: 'destructive',
      })
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    load()
  }, [])

  const openCreate = () => {
    setEditing(null)
    setForm(emptyForm)
    setDialogOpen(true)
  }

  const openEdit = (s: Server) => {
    setEditing(s)
    setForm({
      name: s.name,
      base_url: s.base_url,
      username: s.username,
      password: '',
      status: s.status,
      display_order: s.display_order || 0,
    })
    setDialogOpen(true)
  }

  const save = async (e: React.FormEvent) => {
    e.preventDefault()
    setBusy(true)
    try {
      if (editing) {
        const payload: Partial<NewServer> = {
          name: form.name,
          base_url: form.base_url,
          username: form.username,
          status: form.status,
          display_order: Number(form.display_order) || 0,
        }
        if (form.password) payload.password = form.password
        await updateServer(editing.id, payload)
      } else {
        await createServer({
          name: form.name,
          base_url: form.base_url,
          username: form.username,
          password: form.password,
          status: form.status,
          display_order: Number(form.display_order) || 0,
          tenant_id: user?.tenant_id || '',
          owner_id: user?.id || '',
        })
      }
      toast({ title: editing ? 'Servidor atualizado' : 'Servidor cadastrado' })
      setDialogOpen(false)
      await load()
    } catch (err) {
      toast({
        title: 'Erro ao salvar servidor',
        description: getErrorMessage(err),
        variant: 'destructive',
      })
    } finally {
      setBusy(false)
    }
  }

  const test = async (s: Server) => {
    setTestingId(s.id)
    try {
      const res = await testServerConnection(s.id)
      if (res.success) {
        toast({ title: `Conectado: ${s.name}`, description: res.message || 'Conexão bem-sucedida' })
      } else {
        toast({
          title: `Falha: ${s.name}`,
          description: res.message || res.code || 'Falha de conexão',
          variant: 'destructive',
        })
      }
      await load()
    } catch (err) {
      toast({
        title: 'Erro no teste de conexão',
        description: getErrorMessage(err),
        variant: 'destructive',
      })
    } finally {
      setTestingId(null)
    }
  }

  const remove = async () => {
    if (!deleting) return
    setBusy(true)
    try {
      await deleteServer(deleting.id)
      toast({ title: 'Servidor excluído' })
      setDeleting(null)
      await load()
    } catch (err) {
      toast({ title: 'Erro ao excluir', description: getErrorMessage(err), variant: 'destructive' })
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-bold">Servidores XUI</h2>
          <p className="text-sm text-muted-foreground">
            Cadastre os painéis 3X-UI/XUI. O teste de conexão chama o login real da API do painel.
          </p>
        </div>
        <Button onClick={openCreate}>
          <Plus className="h-4 w-4 mr-2" aria-hidden /> Novo servidor
        </Button>
      </div>

      <Card>
        <CardContent className="p-0">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Nome</TableHead>
                <TableHead>URL</TableHead>
                <TableHead>Status</TableHead>
                <TableHead>Último teste</TableHead>
                <TableHead className="text-right">Ações</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {loading && (
                <TableRow>
                  <TableCell colSpan={5} className="text-center text-muted-foreground py-8">
                    Carregando…
                  </TableCell>
                </TableRow>
              )}
              {!loading && rows.length === 0 && (
                <TableRow>
                  <TableCell colSpan={5} className="text-center text-muted-foreground py-8">
                    Nenhum servidor cadastrado.
                  </TableCell>
                </TableRow>
              )}
              {rows.map((s) => (
                <TableRow key={s.id} className="motion-safe:animate-fade-in">
                  <TableCell className="font-medium">{s.name}</TableCell>
                  <TableCell className="max-w-64 truncate">{s.base_url}</TableCell>
                  <TableCell>
                    <Badge
                      variant={
                        s.status === 'online'
                          ? 'default'
                          : s.status === 'offline'
                            ? 'destructive'
                            : 'outline'
                      }
                    >
                      {s.status}
                    </Badge>
                  </TableCell>
                  <TableCell>{s.last_check_at ? formatDateTime(s.last_check_at) : '—'}</TableCell>
                  <TableCell className="text-right">
                    <div className="flex justify-end gap-1">
                      <Button
                        size="sm"
                        variant="outline"
                        onClick={() => test(s)}
                        disabled={testingId === s.id}
                        aria-label={`Testar conexão de ${s.name}`}
                      >
                        <PlugZap
                          className={'h-4 w-4' + (testingId === s.id ? ' animate-pulse' : '')}
                          aria-hidden
                        />
                      </Button>
                      <Button
                        size="sm"
                        variant="outline"
                        onClick={() => openEdit(s)}
                        aria-label={`Editar ${s.name}`}
                      >
                        <Pencil className="h-4 w-4" aria-hidden />
                      </Button>
                      <Button
                        size="sm"
                        variant="destructive"
                        onClick={() => setDeleting(s)}
                        aria-label={`Excluir ${s.name}`}
                      >
                        <Trash2 className="h-4 w-4" aria-hidden />
                      </Button>
                    </div>
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Dialog open={dialogOpen} onOpenChange={setDialogOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{editing ? 'Editar servidor' : 'Novo servidor XUI'}</DialogTitle>
            <DialogDescription>
              Credenciais ficam apenas no backend (nunca expostas na resposta da API).
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={save} className="space-y-4">
            <div className="space-y-2">
              <Label htmlFor="s-name">Nome</Label>
              <Input
                id="s-name"
                required
                autoComplete="off"
                value={form.name}
                onChange={(e) => setForm({ ...form, name: e.target.value })}
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="s-url">URL base (ex.: https://servidor.exemplo.com.br)</Label>
              <Input
                id="s-url"
                type="url"
                required
                autoComplete="url"
                value={form.base_url}
                onChange={(e) => setForm({ ...form, base_url: e.target.value })}
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="s-user">Usuário do painel</Label>
              <Input
                id="s-user"
                required
                autoComplete="off"
                value={form.username}
                onChange={(e) => setForm({ ...form, username: e.target.value })}
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="s-pass">
                {editing ? 'Nova senha (opcional)' : 'Senha do painel'}
              </Label>
              <Input
                id="s-pass"
                type="password"
                autoComplete="new-password"
                required={!editing}
                value={form.password}
                onChange={(e) => setForm({ ...form, password: e.target.value })}
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="s-order">Ordem de exibição</Label>
              <Input
                id="s-order"
                type="number"
                inputMode="numeric"
                value={form.display_order}
                onChange={(e) => setForm({ ...form, display_order: Number(e.target.value) })}
              />
            </div>
            <DialogFooter>
              <Button type="button" variant="ghost" onClick={() => setDialogOpen(false)}>
                Cancelar
              </Button>
              <Button type="submit" disabled={busy}>
                {busy ? 'Salvando…' : 'Salvar'}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <Dialog open={!!deleting} onOpenChange={(o) => !o && setDeleting(null)}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Excluir servidor</DialogTitle>
            <DialogDescription>
              Excluir “{deleting?.name}”? Não pode ser desfeito.
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button variant="ghost" onClick={() => setDeleting(null)}>
              Cancelar
            </Button>
            <Button variant="destructive" onClick={remove} disabled={busy}>
              {busy ? 'Excluindo…' : 'Excluir'}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Card>
        <CardHeader>
          <CardTitle className="text-base flex items-center gap-2">
            <RefreshCw className="h-4 w-4 text-primary" aria-hidden /> Sincronização
          </CardTitle>
        </CardHeader>
        <CardContent className="text-sm text-muted-foreground">
          O botão de teste executa o login real na API do painel XUI e registra o resultado
          (online/offline, latência e horário) no banco. A sincronização de contas clientes é
          executada pelo mesmo endpoint quando o painel responde.
        </CardContent>
      </Card>
    </div>
  )
}

export default Servers
