FROM node:24-alpine AS ui
WORKDIR /build
COPY frontend/package*.json ./
RUN npm ci
COPY frontend/index.html frontend/tsconfig.json ./
COPY frontend/src ./src
RUN npm run build

FROM python:3.12-slim
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 SOBIO_ENV=production
COPY backend/requirements-mvp.txt backend/
RUN pip install --no-cache-dir -r backend/requirements-mvp.txt
COPY backend/sobio backend/sobio
COPY --from=ui /build/dist frontend/dist
USER 65534:65534
EXPOSE 8000
CMD ["sh", "-c", "exec uvicorn sobio.api:app --app-dir backend --host 0.0.0.0 --port \"${PORT:-8000}\" --no-access-log --no-proxy-headers --no-server-header"]
