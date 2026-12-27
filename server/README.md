# 눈덩이 대소동 멀티플레이 릴레이 서버 배포 가이드 (2중/3중 서버 구성)

학교·기관 방화벽(8000 포트 차단, UDP 차단)을 통과하기 위해 **모든 서버는 표준 `wss://` (443 포트)** 로 동작합니다.
아래 두 가지 서버 중 2~3곳에 배포한 뒤, 배포된 `wss://...` 주소를 `scripts/network_manager.gd`의 `DEFAULT_SERVERS`에 넣으면 **자동 3중 폴백 + 방 코드 자동 라우팅(`1-xxxx`, `2-xxxx`, `3-xxxx`)** 이 즉시 작동합니다.

---

## 1차 주 서버 추천: Cloudflare Workers (무료 / 443 포트 / 콜드스타트 없음)

```bash
cd server/cloudflare-worker
npm install
npx wrangler login
npx wrangler deploy
```

배포 후 출력되는 주소(예: `https://nunu-relay.내계정.workers.dev`)를 `wss://nunu-relay.내계정.workers.dev/ws` 형태로 1차 서버에 등록하세요.

---

## 2차 / 3차 백업 서버 추천: Node.js 릴레이 (Render / Fly.io / Cloudtype / 로컬)

### 로컬 테스트 실행
```bash
cd server/node-relay
npm install
npm start
# 기본 포트 3000 (ws://localhost:3000/ws)
```

### 클라우드 무료 배포 (모두 자동 443 WSS 제공)
- **Render**: New Web Service → Root Directory: `server/node-relay` → Build: `npm install`, Start: `npm start` → 주소: `wss://내앱.onrender.com/ws`
- **Fly.io**: `server/node-relay` 폴더에서 `fly launch` → `fly deploy` → 주소: `wss://내앱.fly.dev/ws`
- **Cloudtype (국내 리전, 핑 매우 낮음)**: Node.js 앱 생성 → `server/node-relay` 배포 → `wss://...` 주소 사용

---

## 웹 배포 시 URL 파라미터로 서버 주소 즉시 교체하기
게임 빌드를 다시 하지 않고도 웹 URL 뒤에 파라미터를 붙여 서버를 지정할 수 있습니다:
`https://내게임주소/?s1=wss://서버1/ws&s2=wss://서버2/ws&s3=wss://서버3/ws`
