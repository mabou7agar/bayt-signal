# Cloudflare Zero Trust Setup (Dynamic IP + No Port Forwarding)

Because your home ISP assigns a **dynamic IP address**, we use a **Cloudflare Tunnel (`cloudflared`)** running on the Raspberry Pi 2. The Pi maintains an outbound encrypted tunnel to Cloudflare's edge—your home IP can change at any time and your domain (`https://home-pi.yourdomain.com`) stays online automatically with **zero open router ports**.

---

## Step 1: Create the Cloudflare Tunnel

1. Log in to the [Cloudflare Zero Trust Dashboard](https://one.dash.cloudflare.com/).
2. Go to **Networks → Tunnels** → click **Create a tunnel**.
3. Choose **Cloudflared**, name it `father-home-pi2`, and save.
4. Copy the **install token** shown on the connector page (the `eyJ...` string).
5. On your Raspberry Pi 2 (after running `deploy/install_pi2.sh`), run:
   ```bash
   sudo cloudflared service install <YOUR_TUNNEL_TOKEN>
   sudo systemctl status cloudflared
   ```
6. Back in Cloudflare Dashboard → **Public Hostname** tab → **Add a public hostname**:
   - **Subdomain**: `home-pi`
   - **Domain**: `yourdomain.com`
   - **Service Type**: `HTTP`
   - **URL**: `127.0.0.1:8000`
7. Save. Your Pi 2 FastAPI server is now reachable over HTTPS & WSS at `https://home-pi.yourdomain.com` even when your ISP changes your IP!

---

## Step 2: Lock It Down with Cloudflare Access Service Token

To protect your home relays from the public internet without showing a browser login screen inside the Flutter app:

1. In Cloudflare Zero Trust Dashboard, go to **Access → Service Auth → Service Tokens**.
2. Click **Create Service Token**, name it `father-home-flutter-app`, and copy:
   - `CF-Access-Client-Id`
   - `CF-Access-Client-Secret` *(shown once — save it safely!)*
3. Go to **Access → Applications → Add an application → Self-hosted**:
   - **Application name**: `Father System Home`
   - **Subdomain / Domain**: `home-pi.yourdomain.com`
4. Add a Policy:
   - **Policy name**: `Allow Mobile App Service Token`
   - **Action**: **`Service Auth`** *(Important: do NOT choose "Allow" or it will redirect to a browser login page)*
   - **Include rule**: **Service Token** → select `father-home-flutter-app`
5. Save the application.

---

## Step 3: Enable Strict Header Verification on the Raspberry Pi 2

Edit `/opt/father-home/pi-server/.env`:
```env
REQUIRE_CF_ACCESS=true
CF_EXPECTED_CLIENT_ID=<your-cf-access-client-id>
```
Restart the backend:
```bash
sudo systemctl restart father-home
```

---

## Step 4: Configure the Flutter App

Open the Flutter app → **Settings** tab and enter:
- **Server Base URL**: `https://home-pi.yourdomain.com`
- **App API Key**: the `API_KEY` from `/opt/father-home/pi-server/.env`
- **CF-Access-Client-Id**: from Step 2
- **CF-Access-Client-Secret**: from Step 2

Tap **Test** → **Save & Connect**. Both REST API calls and the live WebSocket (`/ws`) automatically authenticate through Cloudflare Zero Trust!
