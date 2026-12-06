// Integrações bloqueadas por credencial — estado explícito "aguardando credencial", nada simulado.
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card'
import { Badge } from '@/components/ui/badge'

interface Item {
  name: string
  desc: string
  blockedBecause: string
  adapter: string
}

const blocked: Item[] = [
  {
    name: 'WhatsApp / Evolution API',
    desc: 'Envio de mensagens, notificações de vencimento e cobranças automáticas.',
    blockedBecause: 'Requer URL da instância Evolution e chave de API.',
    adapter:
      'Adaptador pronto em pocketbase/hooks/gestor_xui.pb.js (rotas /backend/v1/integrations/whatsapp).',
  },
  {
    name: 'Telegram',
    desc: 'Notificações de eventos e alertas para o administrador e revendedores.',
    blockedBecause: 'Requer token de bot do Telegram.',
    adapter: 'Contrato do adaptador definido (enviar mensagem por chat id).',
  },
  {
    name: 'Mercado Pago',
    desc: 'Geração de cobranças Pix/boleto e baixa automática de pagamentos.',
    blockedBecause: 'Requer access token do Mercado Pago (produção ou sandbox).',
    adapter: 'Contrato: criar cobrança → receber webhook → liberar créditos.',
  },
  {
    name: 'InfinitePay',
    desc: 'Link de pagamento e confirmação de crédito automático.',
    blockedBecause: 'Requer credencial de API da InfinitePay.',
    adapter: 'Contrato: criar cobrança → webhook de confirmação.',
  },
  {
    name: 'PagGP',
    desc: 'Pagamentos instantâneos para renovação de planos.',
    blockedBecause: 'Requer credencial de API do PagGP.',
    adapter: 'Contrato: criar cobrança → webhook → renovação automática.',
  },
  {
    name: 'IA / CRM / SDR',
    desc: 'Assistente de vendas e atendimento automático (agente nativo Skip Cloud).',
    blockedBecause: 'Requer chave configurada de provedor de IA no backend.',
    adapter: 'Estrutura de agente já disponível no backend ($ai.agents); falta a credencial.',
  },
]

const Integrations = () => (
  <div className="space-y-4">
    <div>
      <h2 className="text-2xl font-bold">Integrações</h2>
      <p className="text-sm text-muted-foreground">
        Nenhuma integração é simulada: sem credencial real, o recurso fica explicitamente bloqueado.
      </p>
    </div>
    <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
      {blocked.map((item) => (
        <Card key={item.name} className="border-destructive/40 motion-safe:animate-fade-in-up">
          <CardHeader className="pb-2">
            <div className="flex items-start justify-between gap-2">
              <CardTitle className="text-base">{item.name}</CardTitle>
              <Badge variant="destructive">aguardando credencial</Badge>
            </div>
            <CardDescription>{item.desc}</CardDescription>
          </CardHeader>
          <CardContent className="text-xs text-muted-foreground space-y-1">
            <p>
              <span className="font-medium text-foreground">Bloqueado porque:</span>{' '}
              {item.blockedBecause}
            </p>
            <p>{item.adapter}</p>
          </CardContent>
        </Card>
      ))}
    </div>
  </div>
)

export default Integrations
