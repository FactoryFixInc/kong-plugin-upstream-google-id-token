local PLUGIN_NAME = "upstream-google-id-token"

-- helper function to validate data against a schema
local validate
do
    local validate_entity = require("spec.helpers").validate_plugin_config_schema
    local plugin_schema = require("kong.plugins." .. PLUGIN_NAME .. ".schema")

    function validate(data)
        return validate_entity(data, plugin_schema)
    end
end

describe(PLUGIN_NAME .. ": (schema)", function()

    it("accepts an empty conf", function()
        local plugin_schema = require("kong.plugins." .. PLUGIN_NAME .. ".schema")
        assert(validate({}, plugin_schema))
    end)

    it("accepts a ttl value for the id token cache", function()
        local ok, err = validate({
            id_token_cache_ttl = 60
        })
        assert.is_nil(err)
        assert.is_truthy(ok)
    end)

    it("accepts only intergers for id_token_cache_ttl", function()
        local ok, err = validate({
            id_token_cache_ttl = "60"
        })
        assert.falsy(ok)
        assert.same({
            id_token_cache_ttl = 'expected an integer'
        }, err.config)
    end)

    it("accepts only intergers between 0 and 3600 for id_token_cache_ttl", function()
        local ok, err = validate({
            id_token_cache_ttl = 7200
        })
        assert.falsy(ok)
        assert.same({
            id_token_cache_ttl = 'value should be between 0 and 3600'
        }, err.config)
    end)

    describe("cache_ttl", function()
        local access = require("kong.plugins." .. PLUGIN_NAME .. ".access")
        local NOW = 1700000000

        -- a token whose payload carries only `exp`; the signature is not read
        local function token_expiring_in(seconds)
            local payload = ngx.encode_base64('{"exp":' .. (NOW + seconds) .. '}'):gsub("+", "-"):gsub("/", "_"):gsub("=", "")
            return "e30." .. payload .. ".sig"
        end

        it("keeps a margin before a fresh token expires", function()
            assert.equal(3300, access.cache_ttl(3600, token_expiring_in(3600), NOW))
        end)

        it("shortens the ttl for a token that is already partly used", function()
            assert.equal(1500, access.cache_ttl(3300, token_expiring_in(1800), NOW))
        end)

        it("never goes below 1 second, since 0 means never expire", function()
            assert.equal(1, access.cache_ttl(3300, token_expiring_in(100), NOW))
        end)

        it("uses the configured ttl when it is shorter", function()
            assert.equal(60, access.cache_ttl(60, token_expiring_in(3600), NOW))
        end)

        it("applies no cap when the configured ttl is 0, null or unset", function()
            for _, configured in ipairs({ 0, ngx.null }) do
                assert.equal(3300, access.cache_ttl(configured, token_expiring_in(3600), NOW))
                assert.equal(1500, access.cache_ttl(configured, token_expiring_in(1800), NOW))
            end
            assert.equal(1500, access.cache_ttl(nil, token_expiring_in(1800), NOW))
        end)

        it("caps at 3300 when the token has no readable exp", function()
            assert.equal(3300, access.cache_ttl(3600, "not-a-jwt", NOW))
            assert.equal(60, access.cache_ttl(60, "not-a-jwt", NOW))
            assert.equal(3300, access.cache_ttl(0, "not-a-jwt", NOW))
        end)
    end)

end)
