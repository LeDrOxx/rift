import { hostname } from 'node:os';
import WebSocket from 'ws';
import { RiftClient as SharedClient, type SocketFactory, type TokenStore } from '../../shared/agentClient';

export { adminEndpoint, adminRequest, agentPort, NOT_RUNNING, RIFT_DIR, PROTOCOL_VERSION, RpcError } from '../../shared/agentClient';
export type { ConnState, TokenStore } from '../../shared/agentClient';

/** The extension's connection to the local agent (the shared client, as `vscode`). */
export class RiftClient extends SharedClient {
  constructor(tokens: TokenStore) {
    super(tokens, { kind: 'vscode', deviceName: `VS Code (${hostname().replace(/\.local$/, '')})`, WebSocket: WebSocket as unknown as SocketFactory });
  }
}
