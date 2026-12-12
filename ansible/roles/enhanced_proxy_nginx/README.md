# Enhanced Proxy Configuration for Semaphore

This enhanced proxy configuration supports both **OAuth2-protected** and **traditional proxy** modes, giving you complete flexibility in how services are exposed.

## Features

### Dual Mode Support
- **OAuth2 Mode**: Full OAuth2-proxy authentication with SSO support
- **Traditional Mode**: Standard reverse proxy without authentication
- **Mixed Mode**: Different proxy modes for different services in a single deployment

### Key Capabilities
- Service-level proxy mode configuration
- IP-based access control for traditional proxy
- Optional caching for traditional proxy
- Rate limiting support
- Comprehensive logging and monitoring
- SELinux automatic configuration
- SSL/TLS management
- WebSocket support

## Configuration

### 1. Setting the Default Proxy Mode

In your inventory variables or playbook, set the default mode:

```yaml
# OAuth2 mode (default - requires authentication)
proxy_mode: "oauth2"

# Traditional mode (no authentication)
proxy_mode: "traditional"
```

### 2. Service-Level Overrides

You can override the proxy mode for specific services:

```yaml
service_proxy_overrides:
  dashboard: "traditional"     # No auth for dashboard
  grafana: "traditional"       # Grafana has its own auth
  sonarr: "oauth2"             # Force OAuth2 for sonarr
```

### 3. Service Configuration

Each service can be configured with mode-specific options:

```yaml
oauth2_services:
  # OAuth2-protected service
  - name: "sonarr"
    domain: "sonarr.example.com"
    backend_host: "10.0.1.10"
    backend_port: "8989"
    auth_type: "simple"          # OAuth2 auth type
    proxy_mode: "oauth2"          # Explicit mode
    ssl_domain: "example.com"
    description: "Sonarr TV Management"
    health_check: "/ping"
    
  # Traditional proxy service
  - name: "dashboard"
    domain: "dash.example.com"
    backend_host: "10.0.1.20"
    backend_port: "3000"
    proxy_mode: "traditional"     # No authentication
    ssl_domain: "example.com"
    description: "Dashboard"
    # Traditional proxy specific options
    allowed_ips:                  # IP whitelist (optional)
      - "10.0.0.0/8"
      - "192.168.0.0/16"
    allow_http: false             # Force HTTPS
    enable_caching: true          # Enable caching
    cache_valid_time: "5m"        # Cache duration
```

Further per-service options:

- `required_groups`, `required_roles`, `required_client_roles` — restrict an oauth2
  service to members. They are passed to oauth2-proxy as `allowed_groups` on a
  per-vhost auth endpoint: groups as named, realm roles as `role:<name>`, client roles
  as `role:<client>:<name>` (client from `enhanced_proxy_nginx_oauth2_client_id`).
  oauth2-proxy answers 401 without a session (sent to sign-in) and 403 for a session
  without the membership.

- `cloudflare_origin_pull` — require Cloudflare Authenticated Origin Pulls. Requests
  without Cloudflare's client certificate get a 403, except from addresses matching
  `bypass_remote_addr_regex` (LAN clients reaching the host via split DNS).
  ```yaml
  cloudflare_origin_pull:
    ca_path: "/etc/nginx/ssl/cloudflare/authenticated_origin_pull_ca.pem"
    bypass_remote_addr_regex: "^(10\\.37\\.|fd00:1337:1337:)"
  ```
- `public_paths` — publish only these paths; every other path on the host is a 404.
  Takes the place of `proxy_mode`: no auth, no oauth2 helpers, no health endpoints.
  `X-Forwarded-For` is overwritten with the client address rather than appended.
  ```yaml
  public_paths:
    - match: "~"                      # nginx location modifier; default "="
      path: "^/hold/[A-Za-z0-9_.-]{1,512}$"
      methods: ["GET", "POST"]        # default ["GET"]; others get 403
      client_max_body_size: "1k"      # optional
  ```
- `overwrite_forwarded_for` — send `X-Forwarded-For: $remote_addr` instead of appending
  to what the client sent. For backends that trust the header from any source and read
  its leftmost entry (uvicorn's `--forwarded-allow-ips *`), where appending lets a client
  choose the address used for rate limits and logs. Default `false`.
- `gzip` / `hide_backend_headers` — per-service overrides of the traditional-mode
  `enable_gzip` and `hide_backend_headers` settings.

A service's mode is, in order: a survey override for it (`service_override_string`),
the `proxy_mode` it declares, then the play's `proxy_mode`.

## Whole-host management (2026-12)

The role can own every file nginx loads on a proxy, not only the oauth2 and
traditional vhosts. Everything below is **off by default**; each proxy group
turns on what it needs in `group_vars/<group>/proxy_vars_enhanced.yml`.

### Service kinds
`kind` on an `oauth2_services` entry picks its template
(`enhanced_proxy_nginx_kind_templates`). The file is
`sites-available/<file>` (default `<domain>.conf`), linked into `sites-enabled`.

| kind | Template | Required keys | Knobs |
|---|---|---|---|
| `proxy` (default) | `nginx-site-unified.conf.j2` | backend_host, backend_port, ssl_domain | proxy_mode, auth_type, health_check, custom_headers, allowed_ips, proxy_timeout, client_max_body_size, overwrite_forwarded_for, public_paths, cloudflare_origin_pull, `ssl_stapling` (+ `ssl_stapling_resolver`), `extra_locations` (verbatim, before `location /`) |
| `direct` | `sites/direct.conf.j2` | backend_host, backend_port, ssl_domain | resolver, `http2_directive: false` (omit the `http2` line) |
| `static_root` | `sites/static_root.conf.j2` | domain, backend_host, backend_port, ssl_domain | server_names (default apex + www) |
| `default_server` | `sites/default_server.conf.j2` | file | stub_status_allow |
| `upstream_proxy` | `sites/upstream_proxy.conf.j2` | domain, ssl_domain, `upstream` (or backend_host + backend_port) | `ssl_profile: options_ssl` (default; certbot include after `location /`) or `inline_stapled` (stapled SSL with the intermediate ciphers at the top), `location_directives` (replaces `enhanced_proxy_nginx_upstream_proxy_location_directives`, the amp-family list before `proxy_pass`), `location_directives_after`, `hsts`, `http_redirect_server`, `per_vhost_logs: false` |
| `nextcloud` | `sites/nextcloud.conf.j2` | domain, ssl_domain, `upstream` | proxy_timeout (send/read, default 60s), proxy_connect_timeout, client_max_body_size (default 10G) |
| `plex` | `sites/plex.conf.j2` | domain, ssl_domain, `upstream` (default plex_backend) | proxy_timeout (default 7200s), hsts (verbatim value), connection_header, ssl_trusted_certificate, extra_server_directives (`''` = blank line), resolver |
| `raw` | `sites/raw.conf.j2` | file, server_config | raw_reason. Last resort: justify each use. |

Every kind that writes a per-vhost file `access_log` uses the macros in
`macros.j2` (HTTP/2 state, log lines, proxy headers).

### Flags
| Variable | Effect |
|---|---|
| `enhanced_proxy_nginx_manage_main_conf` + `enhanced_proxy_nginx_main_conf` | Render `/etc/nginx/nginx.conf` (keys documented in `templates/nginx.conf.j2`). Keeps the literal `stream {` and the `# BEGIN/END ANSIBLE MANAGED STREAM` markers that `deploy_mqtt_proxy.yml` looks for. |
| `enhanced_proxy_nginx_stream_forwards` | TCP forwards in `stream.d/traditional-proxy-common.stream.conf` (`stream.d/mqtt.conf` stays with `deploy_mqtt_proxy.yml`). |
| `enhanced_proxy_nginx_vlogs_enabled` | Access logs to VictoriaLogs: `vl_json` + http-level syslog line in nginx.conf, and the syslog line after every vhost file `access_log`. Per service `vlogs: false` opts out. Query strings are never shipped. |
| `enhanced_proxy_nginx_blank_default_443` | `default-443.conf`: 443 `default_server` answering 200 with an empty body for unknown names and the bare IP. Off removes the file. |
| `enhanced_proxy_nginx_upstreams` | http-level `upstream` blocks in `enhanced_proxy_nginx_upstreams_file` (default `conf.d/upstreams.conf`; must be included at http level). Entries: name, server, keepalive; keepalive_timeout/keepalive_requests default 60s/1000, `''` omits. Services name them in `upstream`. |
| `enhanced_proxy_nginx_manage_options_ssl` | Render certbot's shared `/etc/letsencrypt/options-ssl-nginx.conf` (`enhanced_proxy_nginx_options_ssl_path`). It is then also part of the pre-write snapshot. |
| `enhanced_proxy_nginx_retired_domains` | `<domain>.conf` removed from sites-enabled and sites-available. |
| `enhanced_proxy_nginx_remove_default_configs` | Delete `sites-enabled/default` and `<conf_d>/default.conf` (off: nginx-dmz's package `conf.d/default.conf` must stay). |
| `enhanced_proxy_nginx_selinux_label_ports` | Add backend ports to `http_port_t` (off: `httpd_can_network_connect` is on). |

### Safety (every real run)
1. `nginx -t` must pass before anything is written.
2. `/etc/nginx` (minus `backups/`) is tarred to `/root/nginx-pre-role-<epoch>.tgz` (0600, holds
   `ssl/`); the newest 5 are kept, and a run that changes nothing deletes its own.
3. Writes, links and removals run in a block; then `nginx -t`, reload, and proof that new
   workers started (by PID) with no `[emerg]` since. Any failure restores the tar and fails.
4. The restore needs only SSH (Semaphore clones over `git.push-lab.com:2222`, which
   nginx-internal serves). Every run prints the commands:
   ```
   sudo find /etc/nginx -mindepth 1 -maxdepth 1 ! -name backups ! -name ssl -exec rm -rf {} +
   sudo tar xzf /root/nginx-pre-role-<epoch>.tgz -C / && sudo restorecon -R /etc/nginx; sudo nginx -t && sudo systemctl reload nginx
   ```

### Render mode
`-e enhanced_proxy_nginx_render_dir=/some/dir` writes every managed file to
`/some/dir/<inventory_hostname>/<absolute path>` on the controller and changes nothing on the
host (no links, cleanup, SELinux, `nginx -t`, reload or post tasks). Use it to diff a change
against the live config before applying.

## Usage Examples

### Example 1: All Services with OAuth2

```yaml
---
- name: Deploy OAuth2 proxy for all services
  hosts: nginx_internal
  vars:
    proxy_mode: "oauth2"
    oauth2_proxy_host: "sso.example.com"
    oauth2_proxy_port: "4180"
  roles:
    - enhanced_proxy_nginx
```

### Example 2: All Services as Traditional Proxy

```yaml
---
- name: Deploy traditional proxy for all services
  hosts: nginx_internal
  vars:
    proxy_mode: "traditional"
    traditional_proxy_config:
      enable_caching: true
      enable_gzip: true
      enable_rate_limiting: false
  roles:
    - enhanced_proxy_nginx
```

### Example 3: Mixed Mode Deployment

```yaml
---
- name: Deploy mixed proxy configuration
  hosts: nginx_internal
  vars:
    proxy_mode: "oauth2"  # Default mode
    service_proxy_overrides:
      dashboard: "traditional"
      grafana: "traditional"
      truenas: "traditional"
    oauth2_proxy_host: "sso.example.com"
    oauth2_proxy_port: "4180"
  roles:
    - enhanced_proxy_nginx
```

### Example 4: Using Semaphore Survey

When using Semaphore, you can create a survey with:

```yaml
survey_spec:
  - question_name: Proxy Mode
    question_description: Select proxy mode for deployment
    variable: proxy_mode
    type: multiplechoice
    choices:
      - oauth2
      - traditional
    default: oauth2
    required: true
    
  - question_name: Target Services
    question_description: Comma-separated list of services (leave empty for all)
    variable: target_services_input
    type: text
    default: ""
    required: false
    
  - question_name: Enable Caching
    question_description: Enable caching for traditional proxy mode
    variable: traditional_proxy_config.enable_caching
    type: multiplechoice
    choices:
      - true
      - false
    default: false
    required: false
```

## Traditional Proxy Configuration Options

### Basic Settings

```yaml
traditional_proxy_config:
  # Caching
  enable_caching: false
  cache_valid_time: "1h"
  
  # Performance
  enable_gzip: true
  proxy_buffering: "off"
  client_max_body_size: "100M"
  proxy_timeout: "60s"   # traditional mode: a service can override with its own `proxy_timeout`
  
  # Rate limiting
  enable_rate_limiting: false
  rate_limit: "10r/s"
  
  # Logging
  enable_access_logs: true
  enable_error_logs: true
  
  # Security
  hide_backend_headers: true
  enable_status_page: false
```

### IP-Based Access Control

For traditional proxy mode, you can restrict access by IP:

```yaml
- name: "internal-app"
  proxy_mode: "traditional"
  allowed_ips:
    - "10.0.0.0/8"      # Internal network
    - "192.168.1.0/24"  # VPN network
    - "203.0.113.5"     # Specific IP
```

### Caching Configuration

Enable caching for better performance:

```yaml
- name: "static-site"
  proxy_mode: "traditional"
  enable_caching: true
  cache_valid_time: "1h"  # Cache for 1 hour
```

## OAuth2 Mode Configuration

### Authentication Types

```yaml
auth_type: "none"    # No authentication
auth_type: "simple"  # Basic OAuth2 authentication
auth_type: "groups"  # Group-based access control
auth_type: "roles"   # Role-based access control
```

### Group-Based Access

```yaml
- name: "admin-panel"
  proxy_mode: "oauth2"
  auth_type: "groups"
  required_groups:
    - "admin"
    - "devops"
```

### Role-Based Access

```yaml
- name: "monitoring"
  proxy_mode: "oauth2"
  auth_type: "roles"
  required_roles:
    - "monitoring:admin"
    - "monitoring:viewer"
```

## Generated Nginx Configuration

The playbook generates different configurations based on the proxy mode:

### OAuth2 Mode
- Includes OAuth2 authentication headers
- SSO logout support
- ID token extraction
- Group/role validation

### Traditional Mode
- Direct proxy to backend
- Optional IP whitelisting
- Optional caching
- Rate limiting support
- No authentication overhead

## Troubleshooting

### Check Service Mode

To verify which mode a service is using:

```bash
# Check nginx configuration
grep "Proxy Mode:" /etc/nginx/sites-enabled/*.conf

# View service-specific config
cat /etc/nginx/sites-enabled/service.example.com.conf | head -5
```

### Test Configuration

```bash
# Test nginx configuration
nginx -t

# Reload nginx
systemctl reload nginx
```

### Verify SELinux Settings

For RHEL-based systems:

```bash
# Check SELinux status
getenforce

# View configured ports
semanage port -l | grep http_port_t

# Check httpd network permissions
getsebool httpd_can_network_connect
```

## Migration Guide

### From Pure OAuth2 to Mixed Mode

1. Update your variables to include proxy mode:
   ```yaml
   proxy_mode: "oauth2"  # Default
   service_proxy_overrides:
     service_name: "traditional"
   ```

2. Run the playbook:
   ```bash
   ansible-playbook deploy_proxy_enhanced.yml
   ```

### From Traditional Proxy to OAuth2

1. Ensure OAuth2-proxy is configured and running
2. Update service configuration:
   ```yaml
   proxy_mode: "oauth2"
   oauth2_proxy_host: "sso.example.com"
   oauth2_proxy_port: "4180"
   ```

3. Deploy the changes:
   ```bash
   ansible-playbook deploy_proxy_enhanced.yml
   ```

## Best Practices

1. **Use OAuth2 by default** for sensitive services
2. **Use traditional proxy** for:
   - Services with built-in authentication (Grafana, TrueNAS)
   - Public-facing services (dashboards)
   - High-traffic APIs that don't need authentication
3. **Enable caching** for static content and APIs with predictable responses
4. **Use IP whitelisting** as additional security for traditional proxy
5. **Monitor logs** regularly for both modes
6. **Test configuration** before deploying to production

## Support

For issues or questions:
1. Check nginx error logs: `/var/log/nginx/*.error.log`
2. Verify service accessibility: `curl -I https://service.example.com/health`
3. Review generated configs: `/etc/nginx/sites-enabled/`
