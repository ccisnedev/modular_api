// Parity guard for the Dart WebSocket fix: an HTTP upgrade must never be answered by the error
// pipeline, and the request logs must never carry the query string (tokens travel there).
//
// Node emits `upgrade` on the http.Server instead of `request`, so an upgrade never enters Express:
// no middleware runs, no 500 is written, nothing is logged. These tests pin that behaviour.
import http from 'node:http';
import type { Server } from 'node:http';
import type { Socket } from 'node:net';

import request from 'supertest';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { ModularApi } from '../../src';
import { apiRegistry } from '../../src/core/registry';

describe('WebSocket upgrade next to ModularApi', () => {
  afterEach(() => {
    apiRegistry.clear();
    vi.restoreAllMocks();
  });

  function captureStdout(): string[] {
    const lines: string[] = [];
    vi.spyOn(process.stdout, 'write').mockImplementation((chunk: unknown) => {
      lines.push(String(chunk));
      return true;
    });
    return lines;
  }

  function closeServer(server: Server): Promise<void> {
    return new Promise((resolve) => {
      server.closeAllConnections();
      server.close(() => resolve());
    });
  }

  it('an upgrade bypasses the pipeline: no 500, no error log, no token in the logs', async () => {
    const lines = captureStdout();
    const api = new ModularApi({ basePath: '/api', title: 'Ws', version: '1.0.0' });
    const server = await api.serve({ port: 0, host: '127.0.0.1' });
    const upgraded = new Promise<string>((resolve) => {
      server.on('upgrade', (req, socket: Socket) => {
        socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n');
        resolve(req.url ?? '');
        socket.end();
      });
    });
    try {
      const { port } = server.address() as { port: number };
      const status = await new Promise<number>((resolve, reject) => {
        const req = http.request({
          host: '127.0.0.1',
          port,
          path: '/ws?token=secret-token',
          headers: { Connection: 'Upgrade', Upgrade: 'websocket' },
        });
        req.on('upgrade', (res, socket) => {
          socket.destroy();
          resolve(res.statusCode ?? 0);
        });
        req.on('response', (res) => resolve(res.statusCode ?? 0));
        req.on('error', reject);
        req.end();
      });

      expect(status).toBe(101);
      expect(await upgraded).toBe('/ws?token=secret-token');
      const output = lines.join('');
      expect(output).not.toContain('Unhandled error');
      expect(output).not.toContain('secret-token');
    } finally {
      await closeServer(server);
    }
  });

  it('request logs carry the path only, never the query string', async () => {
    const lines = captureStdout();
    const api = new ModularApi({ basePath: '/api', title: 'Ws', version: '1.0.0' });
    const server = await api.serve({ port: 0, host: '127.0.0.1' });
    try {
      await request(server).get('/api/nothing?token=secret-token');
      const output = lines.join('');
      expect(output).toContain('request completed');
      expect(output).not.toContain('secret-token');
    } finally {
      await closeServer(server);
    }
  });
});
