# Range take-profit keeper image (its own image; same pattern as order-keeper/Dockerfile). The role is the CONFIGURATION (RANGE_KEEPER_CONFIG) and the
# secrets injected by the host (/etc/pilot/rangekeeper.env). State (cursor, cooldowns, send history, PENDING marker, HALT flag) lives on the volume at /data.
FROM node:22-slim AS build
WORKDIR /app
COPY package.json package-lock.json tsconfig.json tsconfig.build.json ./
RUN npm ci --ignore-scripts
COPY src ./src
RUN npm run build:prod

FROM node:22-slim
ENV NODE_ENV=production
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts && npm cache clean --force
COPY --from=build /app/dist-prod ./dist
COPY config ./config
RUN mkdir -p /data && chown -R node:node /data /app
USER node
VOLUME ["/data"]
ENTRYPOINT ["node", "dist/main.js"]
CMD ["run"]
