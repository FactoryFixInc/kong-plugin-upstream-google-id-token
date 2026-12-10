local helpers = require "spec.helpers"

local PLUGIN_NAME = "upstream-google-id-token"

-- The mock metadata server issues a token that expires 302s after it is minted. With the 300s
-- margin, the plugin must cache it for 2s: a request inside that window reuses the cached token,
-- and one after it fetches a new token.
for _, strategy in helpers.all_strategies() do
    describe(PLUGIN_NAME .. ": (cache ttl follows the token's exp) [#" .. strategy .. "]", function()
        local client

        local function fetch_count()
            local httpc = require("resty.http").new()
            local res = assert(httpc:request_uri("http://127.0.0.1:80/count"))
            return tonumber(res.body)
        end

        lazy_setup(function()
            -- the sa-key spec sets this and leaves it behind; this spec uses the metadata server
            helpers.unsetenv("GOOGLE_APPLICATION_CREDENTIALS")

            local bp = helpers.get_db_utils(strategy == "off" and "postgres" or strategy, nil, {PLUGIN_NAME})

            local route1 = bp.routes:insert({
                hosts = {"test1.com"}
            })
            bp.plugins:insert{
                name = PLUGIN_NAME,
                route = {
                    id = route1.id
                },
                config = {
                    id_token_cache_ttl = 3600
                }
            }

            local fixtures = {
                http_mock = {
                    metadata = [[
                lua_shared_dict mock_metadata 1m;
                server {
                  server_name metadata.google.internal;
                  listen 80;
                  location = /computeMetadata/v1/instance/service-accounts/default/identity {
                    default_type  application/octet-stream;
                    content_by_lua_block {
                      local function b64url(s)
                        return (ngx.encode_base64(s):gsub("+", "-"):gsub("/", "_"):gsub("=", ""))
                      end
                      ngx.shared.mock_metadata:incr("fetches", 1, 0)
                      ngx.say(b64url('{"alg":"RS256"}') .. "." .. b64url('{"exp":' .. (ngx.time() + 302) .. '}') .. ".sig")
                    }
                  }
                  location = /count {
                    content_by_lua_block {
                      ngx.print(ngx.shared.mock_metadata:get("fetches") or 0)
                    }
                  }
                }
                ]]
                },
                dns_mock = helpers.dns_mock.new()
            }
            fixtures.dns_mock:A{
                name = 'metadata.google.internal',
                address = '127.0.0.1'
            }

            assert(helpers.start_kong({
                database = strategy,
                nginx_conf = "spec/fixtures/custom_nginx.template",
                plugins = "bundled," .. PLUGIN_NAME,
                declarative_config = strategy == "off" and helpers.make_yaml_file() or nil
            }, nil, nil, fixtures))
        end)

        lazy_teardown(function()
            helpers.stop_kong(nil, true)
        end)

        before_each(function()
            client = helpers.proxy_client()
        end)

        after_each(function()
            if client then
                client:close()
            end
        end)

        it("reuses the token inside its ttl and fetches a new one after it", function()
            local function request()
                local r = client:get("/request", {
                    headers = {
                        host = "test1.com"
                    }
                })
                assert.response(r).has.status(200)
            end

            request()
            assert.equal(1, fetch_count())

            request()
            assert.equal(1, fetch_count())

            ngx.sleep(3)

            request()
            assert.equal(2, fetch_count())
        end)
    end)
end
