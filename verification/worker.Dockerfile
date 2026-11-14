FROM node:22.23.4-bookworm@sha256:7702d8aa4d5910871692af4480eb3ba86f23047a6417a44d857d06c95d060d3f
USER node
WORKDIR /home/node/dependencies
COPY --chown=node:node Cloudflare/package.json Cloudflare/package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
