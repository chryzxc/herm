import { useStore } from '@nanostores/react'
import { atom } from 'nanostores'
import { useTheme as useDesktopTheme } from '@/themes/context'

type Appearance = { name: string; mode: 'light' | 'dark' }
export const hermTheme = atom<Appearance | null>(null)

// CSS covers the DOM. SDK consumers that paint a canvas also need to observe skin changes.
export function useTheme(): ReturnType<typeof useDesktopTheme> {
  const desktop = useDesktopTheme()
  const appearance = useStore(hermTheme)
  if (!appearance) return desktop
  const { name, mode } = appearance
  return { ...desktop, themeName: name, mode, resolvedMode: mode, renderedMode: mode }
}
