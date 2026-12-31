# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'ipaddr'
require 'net/http'
require 'openssl'
require 'socket'
require 'timeout'

module OpenbenchTaskLayout
  # Server-side downloads that must not reach into the local network (protocols.io images, calendar feeds): every address a
  # host resolves to must be public, the connection is pinned to it, no proxy from the environment, TLS verified.
  module SafeFetch
    BLOCKED = %w(0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24
                 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
                 ::/128 ::1/128 ::ffff:0:0/96 64:ff9b::/96 64:ff9b:1::/48 100::/64 2001::/23 2001:db8::/32 2002::/16
                 3fff::/20 5f00::/16 fc00::/7 fe80::/10 fec0::/10 ff00::/8).map { |n| IPAddr.new(n) }.freeze
    GLOBAL_UNICAST = IPAddr.new('2000::/3') # IPv6 outside it is not public

    # Messages never contain the URL, a header or the body: feed URLs are secrets.
    class Refused < StandardError; end

    class Expired < StandardError; end

    Result = Struct.new(:status, :body, :etag, :last_modified, keyword_init: true)

    module_function

    def public_ip?(address)
      ip = IPAddr.new(address)
      return false if ip.ipv6? && !GLOBAL_UNICAST.include?(ip)

      BLOCKED.none? { |net| net.family == ip.family && net.include?(ip) }
    rescue IPAddr::Error
      false
    end

    # The address to connect to: every address the host resolves to must be public.
    def resolve(host)
      addresses = Addrinfo.getaddrinfo(host, 443, nil, :STREAM).map(&:ip_address).uniq
      raise Refused, 'no address' if addresses.empty?
      raise Refused, 'non-public address' unless addresses.all? { |a| public_ip?(a) }

      addresses.first
    end

    def connection(host, address, open_timeout:, read_timeout:)
      http = Net::HTTP.new(host, 443, nil) # nil: no proxy from the environment
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.ipaddr = address # pinned; SNI and certificate check still use the host name
      http.open_timeout = http.ssl_timeout = open_timeout
      http.read_timeout = http.write_timeout = read_timeout
      http.max_retries = 0
      http
    end

    def allowed_uri(url, hosts)
      uri = URI.parse(url.to_s)
      raise Refused, 'not https' unless uri.is_a?(URI::HTTPS)
      raise Refused, 'port' unless uri.port == 443
      raise Refused, 'userinfo' if uri.userinfo
      raise Refused, 'host not allowed' unless hosts.include?(uri.host.to_s.downcase)

      uri
    rescue URI::Error
      raise Refused, 'bad URL'
    end

    # GET with redirects followed at most `redirects` times, each one checked like the first URL. The body is capped while
    # it arrives (decompressed bytes). -> Result with status 200 or 304.
    def get(url, hosts:, max_bytes:, headers: {}, redirects: 3, deadline: 60, user_agent: 'SciNote calendar')
      Timeout.timeout(deadline, Expired) do
        uri = allowed_uri(url, hosts)
        (redirects + 1).times do
          result, location = request(uri, headers.merge('User-Agent' => user_agent), max_bytes)
          return result unless location

          uri = allowed_uri(URI.join(uri.to_s, location).to_s, hosts)
        end
        raise Refused, 'too many redirects'
      end
    rescue URI::Error
      raise Refused, 'bad URL'
    end

    def request(uri, headers, max_bytes)
      http = connection(uri.host, resolve(uri.host), open_timeout: 10, read_timeout: 20)
      http.start do |conn|
        # no Accept-Encoding here: Net::HTTP then asks for gzip itself and hands over decompressed chunks
        get = Net::HTTP::Get.new(uri.request_uri)
        headers.each { |name, value| get[name] = value }
        conn.request(get) do |response|
          code = response.code.to_i
          return [Result.new(status: 304), nil] if code == 304
          return [nil, response['location'].to_s] if [301, 302, 303, 307, 308].include?(code)
          raise Refused, "HTTP #{code}" unless code == 200

          body = +''.b
          response.read_body do |chunk|
            raise Refused, 'too large' if body.bytesize + chunk.bytesize > max_bytes

            body << chunk
          end
          return [Result.new(status: 200, body: body, etag: response['etag'], last_modified: response['last-modified']), nil]
        end
      end
    end
  end
end
