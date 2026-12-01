FROM node:22-alpine
WORKDIR /app

COPY package.json package-lock.json* ./
RUN if [ -f package-lock.json ]; then npm ci --omit=dev; else npm install --omit=dev; fi

COPY src ./src

ENV INTERVAL_SECONDS=15
ENV KEEPER_BROADCAST=false
USER node
CMD ["node", "src/index.js"]
