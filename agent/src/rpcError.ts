export class RpcError extends Error {
  constructor(public code: string, message: string, public data?: unknown) {
    super(message);
  }
}
