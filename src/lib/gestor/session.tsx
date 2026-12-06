// Sessão e contexto de empresa (tenant) do Gestor XUI.
import { useEffect, useState, createContext, useContext } from 'react'
import pb from '@/lib/pocketbase/client'
import type { AuthRecord } from 'pocketbase'

export interface SessionUser extends AuthRecord {
  role: string
  tenant_id: string
  credits: number
  name: string
  email: string
}

interface SessionContextValue {
  user: SessionUser | null
  loading: boolean
  refresh: () => Promise<void>
  logout: () => Promise<void>
}

const SessionContext = createContext<SessionContextValue>({
  user: null,
  loading: true,
  refresh: async () => {},
  logout: async () => {},
})

export function SessionProvider({ children }: { children: React.ReactNode }) {
  const [user, setUser] = useState<SessionUser | null>(null)
  const [loading, setLoading] = useState(true)

  const refresh = async () => {
    try {
      if (pb.authStore.isValid) {
        // Revalida contra o banco: se o registro sumiu ou o token expirou, desloga.
        const record = await pb.collection('users').authRefresh()
        setUser(record.record as unknown as SessionUser)
      } else {
        setUser(null)
      }
    } catch (_) {
      pb.authStore.clear()
      setUser(null)
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    refresh()
    const unsub = pb.authStore.onChange(() => {
      setUser(pb.authStore.isValid ? (pb.authStore.record as unknown as SessionUser) : null)
      setLoading(false)
    })
    return unsub
  }, [])

  const logout = async () => {
    try {
      await pb.collection('users').authLogout()
    } finally {
      pb.authStore.clear()
      setUser(null)
    }
  }

  return (
    <SessionContext.Provider value={{ user, loading, refresh, logout }}>
      {children}
    </SessionContext.Provider>
  )
}

export function useSession() {
  return useContext(SessionContext)
}

export async function login(email: string, password: string) {
  return await pb.collection('users').authWithPassword(email, password)
}

export async function register(
  name: string,
  email: string,
  password: string,
  passwordConfirm: string,
) {
  return await pb.collection('users').create({ name, email, password, passwordConfirm })
}
