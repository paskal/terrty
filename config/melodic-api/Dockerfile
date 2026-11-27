# syntax=docker/dockerfile:1
# API of melodic dictation, built from its public repository at the newest commit of REF.
ARG NODE_VERSION=22

FROM node:${NODE_VERSION}-bookworm-slim AS build
ARG REF=master
ADD --keep-git-dir=true https://github.com/Ksinia/melodic-dictation-server.git#${REF} /app
WORKDIR /app
RUN git_head=$(cat .git/HEAD) && echo "${git_head#ref: }" > REVISION && rm -rf .git \
	&& npm ci --omit=dev --no-audit --no-fund

FROM node:${NODE_VERSION}-bookworm-slim
WORKDIR /app
COPY --from=build --chown=root:root /app /app
ENV NODE_ENV=production PORT=4000
USER node
EXPOSE 4000
CMD ["node", "index.js"]
