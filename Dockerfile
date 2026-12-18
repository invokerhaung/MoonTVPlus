# ---- 第 1 阶段：安装依赖 ----
FROM node:24-alpine AS deps

# 启用 corepack 并激活 pnpm（Node20 默认提供 corepack）
RUN corepack enable && corepack prepare pnpm@10.14.0 --activate

WORKDIR /app

# 仅复制依赖清单，提高构建缓存利用率
COPY package.json pnpm-lock.yaml ./

# 安装所有依赖（含 devDependencies，后续会裁剪）
RUN pnpm install --frozen-lockfile

# ---- 第 2 阶段：构建项目 ----
FROM node:24-alpine AS builder
RUN corepack enable && corepack prepare pnpm@10.14.0 --activate
WORKDIR /app

# 复制依赖
COPY --from=deps /app/node_modules ./node_modules
# 复制全部源代码
COPY . .

# 在构建阶段也显式设置 DOCKER_ENV，
ENV DOCKER_ENV=true
ENV NEXT_TELEMETRY_DISABLED=1
ENV MOONTV_DISABLE_PWA=1
ENV NODE_OPTIONS=--max-old-space-size=4096

# 生成生产构建
RUN pnpm run build

# 使用 pnpm deploy 提取生产依赖到独立目录
RUN pnpm deploy --filter=. --prod --legacy /tmp/prod-deps

# ---- 第 3 阶段：生成运行时镜像 ----
FROM node:24-alpine AS runner

# 安装 su-exec，用于在 entrypoint 中降权运行
RUN apk add --no-cache su-exec

# 创建非 root 用户
RUN addgroup -g 1001 -S nodejs && adduser -u 1001 -S nextjs -G nodejs

# 复制 entrypoint（支持通过 PUID/PGID 环境变量指定运行 UID/GID）
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

WORKDIR /app
ENV NODE_ENV=production
ENV HOSTNAME=0.0.0.0
ENV PORT=3000
ENV DOCKER_ENV=true
ENV SQLITE_DB_PATH=/app/.data/moontv.db
ENV OFFLINE_DOWNLOAD_DIR=/data

# 从构建器中复制 standalone 输出
COPY --from=builder --chown=nextjs:nodejs /app/.next/standalone ./
# 从构建器中复制 scripts 目录
COPY --from=builder --chown=nextjs:nodejs /app/scripts ./scripts
# 从构建器中复制 migrations 目录
COPY --from=builder --chown=nextjs:nodejs /app/migrations ./migrations
# 从构建器中复制 start.js
COPY --from=builder --chown=nextjs:nodejs /app/start.js ./start.js
# 从构建器中复制自定义 server.js（包含 Socket.IO 支持）
COPY --from=builder --chown=nextjs:nodejs /app/server.js ./server.js
# 自定义 server.js 在运行时会 require('./src/lib/tv-remote-hub.js')。
# Next standalone 只会追踪 Next 应用入口，不会自动包含自定义服务器额外 require 的源文件，
# 因此需要显式复制该运行时模块，避免生产镜像启动时报 Cannot find module。
COPY --from=builder --chown=nextjs:nodejs /app/src/lib/tv-remote-hub.js ./src/lib/tv-remote-hub.js
# 从构建器中复制 public 和 .next/static 目录
COPY --from=builder --chown=nextjs:nodejs /app/public ./public
COPY --from=builder --chown=nextjs:nodejs /app/.next/static ./.next/static

# 从构建器中复制生产依赖（包含 Socket.IO / better-sqlite3）
COPY --from=builder --chown=nextjs:nodejs /tmp/prod-deps/node_modules ./node_modules

# ---- 清理运行期用不到的构建期/异架构原生包（alpine 是 musl，gnu 版用不上）----
# 1) @next/swc-* 两个编译器二进制（~250MB）只在 next build 阶段使用，next start / standalone 运行时不加载
# 2) sharp 的 glibc 版 libvips / sharp-linux-arm64（~17MB）：musl 版才是本镜像实际用的
# 3) @libsql 的 glibc 版原生模块（~8MB）
RUN rm -rf \
  /app/node_modules/.pnpm/@next+swc-linux-arm64-gnu@* \
  /app/node_modules/.pnpm/@next+swc-linux-arm64-musl@* \
  /app/node_modules/.pnpm/node_modules/@next/swc-linux-arm64-gnu \
  /app/node_modules/.pnpm/node_modules/@next/swc-linux-arm64-musl \
  /app/node_modules/.pnpm/next@*/node_modules/@next/swc-linux-arm64-gnu \
  /app/node_modules/.pnpm/next@*/node_modules/@next/swc-linux-arm64-musl \
  /app/node_modules/.pnpm/@img+sharp-libvips-linux-arm64@* \
  /app/node_modules/.pnpm/@img+sharp-linux-arm64@* \
  /app/node_modules/.pnpm/sharp@*/node_modules/@img/sharp-libvips-linux-arm64 \
  /app/node_modules/.pnpm/sharp@*/node_modules/@img/sharp-linux-arm64 \
  /app/node_modules/.pnpm/node_modules/@img/sharp-libvips-linux-arm64 \
  /app/node_modules/.pnpm/node_modules/@img/sharp-linux-arm64 \
  /app/node_modules/.pnpm/@libsql+linux-arm64-gnu@* \
  /app/node_modules/.pnpm/node_modules/@libsql/linux-arm64-gnu \
  /app/node_modules/.pnpm/libsql@*/node_modules/@libsql/linux-arm64-gnu

# 准备 SQLite 数据目录和默认离线下载目录
RUN mkdir -p /app/.data "$OFFLINE_DOWNLOAD_DIR" \
  && chown -R nextjs:nodejs /app/.data "$OFFLINE_DOWNLOAD_DIR"

# 默认以 root 启动，由 entrypoint 按 PUID/PGID 环境变量调整后降权运行
EXPOSE 3000

# 使用自定义启动脚本，先预加载配置再启动服务器
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["node", "start.js"]
