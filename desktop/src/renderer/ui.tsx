import { useState } from 'preact/hooks';
import { svg } from '../../../shared/icons';
import type { RiftApi } from '../common/api';

declare global {
  interface Window {
    rift: RiftApi;
  }
}
/** The main process, through the preload bridge. */
export const rift = window.rift;

export function Icon({ i, size = 16, class: cls }: { i: string; size?: number; class?: string }) {
  return <span class={cls ? `ico ${cls}` : 'ico'} aria-hidden="true" dangerouslySetInnerHTML={{ __html: svg(i, size) }} />;
}

export function Btn(props: { onClick: () => unknown; children: any; kind?: 'primary' | 'secondary' | 'danger' | 'link'; disabled?: boolean; title?: string }) {
  const [busy, setBusy] = useState(false);
  return (
    <button
      class={`btn btn-${props.kind ?? 'secondary'}`}
      disabled={props.disabled || busy}
      title={props.title}
      onClick={async () => {
        setBusy(true);
        try {
          await props.onClick();
        } finally {
          setBusy(false);
        }
      }}
    >
      {busy ? <span class="spinner" /> : null}
      {props.children}
    </button>
  );
}

export function ago(ms?: number): string {
  if (!ms) return 'never';
  const m = Math.round((Date.now() - ms) / 60000);
  return m < 1 ? 'just now' : m < 60 ? `${m} min ago` : m < 1440 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} d ago`;
}

export const errorText = (e: any) => String(e?.message ?? e).replace(/^Error invoking remote method '[^']+': (Error: )?/, '');
