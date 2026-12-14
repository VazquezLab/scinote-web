# frozen_string_literal: true

# Puma configuration for the lab deployment (deploy/bin/scinote-run.sh web). Core's config/puma.rb stays untouched.
# Loopback only (a Tailscale Service proxies to it); one process with core's thread count; a request-body limit, because the proxy has none:
# bodies above PUMA_MAX_BODY_MB (default 60 = the 50 MB upload limit + multipart overhead) get 413 and never reach Rails (fixed-length
# bodies are refused from their Content-Length; a chunked body is refused once it crosses the limit, after Puma buffered up to that much).
web_port = Integer(ENV.fetch('PORT'))
bind "tcp://127.0.0.1:#{web_port}"

threads_count = Integer(ENV.fetch('RAILS_MAX_THREADS', '3'))
threads threads_count, threads_count

http_content_length_limit Integer(ENV.fetch('PUMA_MAX_BODY_MB', '60')) * 1024 * 1024

# SIGTERM (systemctl stop, forwarded by the Apptainer starter) = drain in-flight requests, then a normal exit 0. Puma's default re-raises
# SIGTERM after the graceful stop, so the unit saw exit status 143 and ended "failed" after every orderly stop.
raise_exception_on_sigterm false
