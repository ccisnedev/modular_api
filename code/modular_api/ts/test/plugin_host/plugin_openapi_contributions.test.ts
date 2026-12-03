import { describe, expect, it } from 'vitest';
import request from 'supertest';

import { HOST_API_VERSION, ModularApi } from '../../src';
import type { Plugin, RegisteredPluginRouteView } from '../../src';

// ADR-0003: plugin routes are first-class in OpenAPI and metrics.

function buildBinaryPlugin(): Plugin {
  return {
    manifest: {
      id: 'test.binary',
      displayName: 'Test Binary Plugin',
      version: '1.0.0',
      hostApiVersion: HOST_API_VERSION,
    },
    setup(host) {
      host.registerRoute({
        id: 'binary.photo.get',
        method: 'GET',
        path: '/binaries/photo',
        visibility: 'custom',
        openapi: {
          summary: 'Returns the binary of a photo',
          parameters: [{ name: 'name', in: 'query', required: true, schema: { type: 'string' } }],
          responses: {
            '200': {
              description: 'Photo found',
              content: { 'image/jpeg': { schema: { type: 'string', format: 'binary' } } },
            },
            '404': { description: 'Photo not found' },
          },
        },
        handler: () => ({
          status: 200,
          contentType: 'image/jpeg',
          body: Buffer.from([0xff, 0xd8, 0xff, 0xe0]),
        }),
      });

      host.registerRoute({
        id: 'binary.undocumented.get',
        method: 'GET',
        path: '/binaries/undocumented',
        visibility: 'custom',
        handler: () => ({ status: 200, body: 'ok' }),
      });
    },
  };
}

async function closeServer(server: import('http').Server): Promise<void> {
  await new Promise<void>((resolve, reject) => {
    server.close((error) => {
      if (error) {
        reject(error);
        return;
      }
      resolve();
    });
  });
}

describe('Plugin OpenAPI contributions (ADR-0003)', () => {
  it('documents plugin routes that declare an openapi operation', async () => {
    const api = new ModularApi({
      docs: { access: 'public' },
      health: { details: 'always' },
      basePath: '/api',
      title: 'ADR3',
      version: '1.0.0',
    });
    api.plugin(buildBinaryPlugin());

    const server = await api.serve({ port: 0 });
    try {
      const spec = await request(server).get('/api/openapi.json');
      expect(spec.status).toBe(200);

      const operation = spec.body.paths?.['/api/binaries/photo']?.get;
      expect(operation).toBeDefined();
      expect(operation.summary).toBe('Returns the binary of a photo');
      expect(operation.responses['200'].content['image/jpeg'].schema.format).toBe('binary');
    } finally {
      await closeServer(server);
    }
  });

  it('does not document plugin routes without an openapi operation, nor operational routes', async () => {
    const api = new ModularApi({
      docs: { access: 'public' },
      health: { details: 'always' },
      basePath: '/api',
      title: 'ADR3',
      version: '1.0.0',
    });
    api.plugin(buildBinaryPlugin());

    const server = await api.serve({ port: 0 });
    try {
      const spec = await request(server).get('/api/openapi.json');
      expect(spec.status).toBe(200);

      const paths = spec.body.paths ?? {};
      expect(paths['/api/binaries/undocumented']).toBeUndefined();
      expect(paths['/api/health']).toBeUndefined();
      expect(paths['/api/openapi.json']).toBeUndefined();
    } finally {
      await closeServer(server);
    }
  });

  it('exposes registered plugin routes through the host routes() view', async () => {
    let captured: RegisteredPluginRouteView[] = [];

    const observer: Plugin = {
      manifest: {
        id: 'test.observer',
        displayName: 'Test Observer Plugin',
        version: '1.0.0',
        hostApiVersion: HOST_API_VERSION,
      },
      setup() {
        /* no routes */
      },
      validate(host) {
        captured = host.routes();
        return [];
      },
    };

    const api = new ModularApi({
      docs: { access: 'public' },
      health: { details: 'always' },
      basePath: '/api',
      title: 'ADR3',
      version: '1.0.0',
    });
    api.plugin(buildBinaryPlugin());
    api.plugin(observer);

    const server = await api.serve({ port: 0 });
    try {
      const photoRoute = captured.find((route) => route.path === '/api/binaries/photo');
      expect(photoRoute).toBeDefined();
      expect(photoRoute?.pluginId).toBe('test.binary');
      expect(photoRoute?.method).toBe('GET');
      expect(photoRoute?.visibility).toBe('custom');
      expect(photoRoute?.openapi?.summary).toBe('Returns the binary of a photo');
    } finally {
      await closeServer(server);
    }
  });

  it('labels plugin routes with their real path in http_requests_total (not UNMATCHED)', async () => {
    const api = new ModularApi({
      docs: { access: 'public' },
      health: { details: 'always' },
      basePath: '/api',
      title: 'ADR3',
      version: '1.0.0',
      metricsEnabled: true,
    });
    api.plugin(buildBinaryPlugin());

    const server = await api.serve({ port: 0 });
    try {
      await request(server).get('/api/binaries/photo').expect(200);
      await request(server).get('/api/binaries/photo').expect(200);

      const metrics = await request(server).get('/api/metrics');
      expect(metrics.status).toBe(200);
      expect(metrics.text).toContain('route="/api/binaries/photo"');
      expect(metrics.text).not.toMatch(/route="UNMATCHED"[^\n]*status_code="200"/);
    } finally {
      await closeServer(server);
    }
  });
});
