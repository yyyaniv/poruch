FROM node:22-alpine
WORKDIR /app/stand
COPY stand/package*.json ./
RUN npm ci --ignore-scripts
COPY stand/relay.mjs ./
WORKDIR /app/backend
COPY backend/package*.json ./
RUN npm ci --ignore-scripts
COPY backend/src ./src
COPY backend/migrations ./migrations
USER node
CMD ["npm", "start"]
