/* eslint-disable @typescript-eslint/no-var-requires */

const path = require('path');
const { merge } = require('webpack-merge');
const common = require('./webpack.common.js');
const { stylePaths } = require('./stylePaths.js');
const HOST = process.env.HOST || '0.0.0.0';
const PORT = process.env.PORT || '8006';

// npm run start:mock (MOCK_BACKEND=1): serve the Portal API and the chat WebSocket from src/app/mocks, so the
// screens run with no backend, cluster or model. Persona: add ?as=lena or ?as=omar to any page address.
const MOCK = !!process.env.MOCK_BACKEND;

const cookie = (req, name) => {
  const m = (req.headers.cookie || '').match(new RegExp('(?:^|; )' + name + '=([^;]*)'));
  return m ? decodeURIComponent(m[1]) : undefined;
};

const mockDevServer = () => {
  const mock = require('./src/app/mocks/mockBackend.js');
  const WebSocketServer = require('ws').Server;   // already installed (webpack-dev-server, jsdom)
  const state = mock.createState();
  return {
    // the dev server's own live-reload socket would compete with the mock chat socket under /ws
    webSocketServer: false,
    hot: false,
    liveReload: false,
    open: false,
    setupMiddlewares: (middlewares, devServer) => {
      devServer.app.use((req, res, next) => {
        const url = new URL(req.url, 'http://mock');
        const as = url.searchParams.get('as');
        if (as && mock.PERSONAS.includes(as)) {
          res.setHeader('Set-Cookie', `mock_as=${as}; Path=/`);
          req.headers.cookie = `mock_as=${as}`;
        }
        if (!url.pathname.startsWith('/api/itsm/')) {
          return next();
        }
        let raw = '';
        req.on('data', (chunk) => { raw += chunk; });
        req.on('end', () => {
          let body = {};
          try { body = raw ? JSON.parse(raw) : {}; } catch { body = {}; }
          const out = mock.handle(req.method, url.pathname.slice('/api/itsm'.length),
            Object.fromEntries(url.searchParams), body, cookie(req, 'mock_as') || 'lena', state);
          res.statusCode = out.status;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(out.body));
        });
      });
      return middlewares;
    },
    onListening: (devServer) => {
      const wss = new WebSocketServer({ noServer: true });
      devServer.server.on('upgrade', (req, socket, head) => {
        if (new URL(req.url, 'http://mock').pathname !== '/ws/query') {
          return;
        }
        wss.handleUpgrade(req, socket, head, (ws) => {
          ws.on('message', () => {
            mock.chatFrames().forEach((frame, i) => setTimeout(() => ws.send(JSON.stringify(frame)), 300 * (i + 1)));
          });
        });
      });
    },
  };
};

module.exports = merge(common('development'), {
  mode: 'development',
  devtool: 'eval-source-map',
  devServer: {
    host: HOST,
    port: PORT,
    allowedHosts: 'all',
    historyApiFallback: true,
    open: true,
    static: {
      directory: path.resolve(__dirname, 'dist'),
    },
    client: {
      overlay: true,
    },
    ...(MOCK ? mockDevServer() : {}),
  },
  module: {
    rules: [
      {
        test: /\.css$/,
        include: [...stylePaths],
        use: ['style-loader', 'css-loader'],
      },
    ],
  },
});
