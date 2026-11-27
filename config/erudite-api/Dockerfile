# syntax=docker/dockerfile:1
# API of the erudite game, built from its public repository at the newest commit of REF.
# It runs from the repository root, as on its previous host: the migrations (./migrations) and
# the committed .env are read relative to the working directory.
ARG NODE_VERSION=22

FROM node:${NODE_VERSION}-bookworm-slim AS build
ARG REF=master
ADD --keep-git-dir=true https://github.com/Ksinia/erudite-server.git#${REF} /app
WORKDIR /app
# the build script ends in `tsc || true`, so a failed compile shows up only as a missing dist/index.js
RUN git_head=$(cat .git/HEAD) && echo "${git_head#ref: }" > REVISION && rm -rf .git \
	&& npm ci --no-audit --no-fund \
	&& npm run build \
	&& test -f dist/index.js \
	&& npm prune --omit=dev --no-audit --no-fund

FROM node:${NODE_VERSION}-bookworm-slim
WORKDIR /app
COPY --from=build --chown=root:root /app /app
ENV NODE_ENV=production PORT=4000
USER node
EXPOSE 4000
CMD ["node", "--enable-source-maps", "dist/index.js"]
