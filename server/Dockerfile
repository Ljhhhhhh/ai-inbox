FROM python:3.12-slim-bookworm AS whisper
ARG WHISPER_VERSION=v1.7.6
RUN apt-get update && apt-get install -y --no-install-recommends build-essential cmake git ca-certificates && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch ${WHISPER_VERSION} https://github.com/ggml-org/whisper.cpp /src \
 && cmake -S /src -B /src/build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DWHISPER_BUILD_TESTS=OFF \
 && cmake --build /src/build -j 4 --target whisper-cli

FROM python:3.12-slim-bookworm AS base
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg tini poppler-utils && rm -rf /var/lib/apt/lists/*
COPY --from=ghcr.io/astral-sh/uv:0.9 /uv /usr/local/bin/uv
WORKDIR /app
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy UV_PYTHON_DOWNLOADS=never PATH=/app/.venv/bin:$PATH PYTHONUNBUFFERED=1
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --extra semantic --no-install-project
COPY shiye ./shiye
COPY skills ./skills
RUN uv sync --frozen --no-dev --extra semantic --no-editable \
 && useradd --uid 10001 --create-home shiye && mkdir -p /data /models && chown shiye /data
ENV SHIYE_SKILLS_DIR=/app/skills SHIYE_DATA_DIR=/data SHIYE_HOST=0.0.0.0 HF_HOME=/data/hf
USER shiye
ENTRYPOINT ["tini", "--"]
CMD ["shiye", "api"]

# 默认镜像不含转写程序。需要本机转写时构建 with-whisper。
FROM base AS with-whisper
COPY --from=whisper /src/build/bin/whisper-cli /usr/local/bin/whisper-cli

FROM base AS final
