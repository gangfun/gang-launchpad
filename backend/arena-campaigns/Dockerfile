FROM node:22-alpine AS runtime

WORKDIR /app
ENV NODE_ENV=production
ENV ARENA_CAMPAIGNS_DATA=/data/campaigns.json

COPY package.json ./
COPY src ./src

RUN mkdir -p /data && chown -R node:node /data /app

USER node
EXPOSE 8788

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8788/health || exit 1

CMD ["node", "src/index.js"]
