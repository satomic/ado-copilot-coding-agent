# 构建镜像
docker build -t satomic/ado-copilot-coding-agent-hook .

# 运行容器
docker run -itd \
  --name ado-copilot-coding-agent-hook \
  -p 8080:8080 \
  --env-file .env \
  --restart unless-stopped \
  satomic/ado-copilot-coding-agent-hook