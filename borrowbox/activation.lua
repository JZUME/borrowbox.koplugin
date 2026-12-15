-- Adobe ADEPT activation management for BorrowBox.
--
-- The activation is created on the first download and stored in the
-- BorrowBox data directory via borrowbox.storage. It is an anonymous Adobe
-- device activation unless a ByteBooks ID (formerly Adobe ID) is saved
-- with borrowbox.adobe_account, in which case it is a named activation
-- tied to that account. Adobe ties each loan to the activation that first
-- downloaded it, so the activation can be backed up to and restored from a
-- file. It is only needed to download/decrypt books, not to read them.

local adobe = require("borrowbox.adobe.adobe")
local AdobeAccount = require("borrowbox.adobe_account")
local json = require("json")
local storage = require("borrowbox.storage")
local lfs = require("libs/libkoreader-lfs")

local Activation = {}

-- Returns the restored activation table, or nil and a reason.
function Activation.load()
    return storage.loadActivation()
end

function Activation.exists()
    local attr = lfs.attributes(storage.getActivationPath())
    return attr ~= nil and attr.mode == "file"
end

-- Read the saved activation's sign-in details without decoding its keys
-- (cheap enough for menu labels). Returns nil when there is none, else
-- { named = boolean, username = string|nil }.
function Activation.summary()
    local path = storage.getActivationPath()
    local attr = lfs.symlinkattributes(path)
    if not attr or attr.mode ~= "file" or attr.size > storage.MAX_SIZE then return nil end
    local file = io.open(path, "rb")
    if not file then return nil end
    local contents = file:read("*a")
    file:close()
    local ok, envelope = pcall(json.decode, contents or "")
    if not ok or type(envelope) ~= "table" or type(envelope.activation) ~= "table" then return nil end
    local method = envelope.activation.signInMethod
    local named = type(method) == "string" and method ~= "" and method ~= "anonymous"
    return {
        named = named,
        username = named and type(envelope.activation.username) == "string"
            and envelope.activation.username or nil,
    }
end

-- Copy the current activation file into the data directory before it is
-- replaced, so a replaced activation is never lost outright.
local function keepPrevious()
    if not Activation.exists() then return true end
    local file = io.open(storage.getActivationPath(), "rb")
    if not file then return nil, "Could not read the current activation" end
    local contents = file:read("*a")
    file:close()
    local path = storage.getDataDirectory() .. "/activation-previous-" .. os.date("%Y%m%d-%H%M%S") .. ".json"
    local written, err = storage.writeFile(path, contents)
    if not written then return nil, err end
    return path
end

-- Create a new Adobe activation and save it. Requires network. Uses the
-- saved ByteBooks ID when there is one, otherwise signs in anonymously.
-- Any existing activation is first copied to activation-previous-*.json in
-- the data directory; that path is returned as the second value.
function Activation.create()
    local auth_info, auth_err = adobe.getAuthenticationServiceInfo()
    if not auth_info then return nil, auth_err end

    local account = AdobeAccount.load()
    local creds, sign_in_err
    if account then
        creds, sign_in_err = adobe.signIn(account.method, account.username, account.password, auth_info.certificate)
        if not creds then
            return nil, "ByteBooks ID sign-in failed: " .. tostring(sign_in_err)
        end
    else
        creds, sign_in_err = adobe.signIn("anonymous", "", "", auth_info.certificate)
        if not creds then return nil, sign_in_err end
    end

    local device_uuid, fingerprint_or_err = adobe.activate(creds.user, creds.deviceKey, creds.pkcs12)
    if not device_uuid then return nil, fingerprint_or_err end

    local activation = {
        creds = creds,
        deviceUUID = device_uuid,
        fingerprint = fingerprint_or_err,
        authCert = auth_info.certificate,
    }
    local previous, keep_err = keepPrevious()
    if not previous then return nil, keep_err end
    local saved, save_err = storage.saveActivation(nil, activation)
    if not saved then return nil, save_err end
    return activation, previous ~= true and previous or nil
end

-- Copy the saved activation to `directory`. Returns the backup file path.
function Activation.backup(directory)
    if not Activation.exists() then
        return nil, "There is no activation to back up yet"
    end
    -- Validate before copying so a backup is always restorable.
    local ok, err = storage.loadActivation()
    if not ok then return nil, err end

    local file = io.open(storage.getActivationPath(), "rb")
    if not file then return nil, "Could not read the activation" end
    local contents = file:read("*a")
    file:close()

    local name = "borrowbox-adobe-activation-" .. os.date("%Y%m%d-%H%M%S") .. ".json"
    local path = (directory:gsub("/+$", "")) .. "/" .. name
    local written, write_err = storage.writeFile(path, contents)
    if not written then return nil, write_err end
    return path
end

-- Validate a backup file and make it the active activation.
function Activation.restore(path)
    local activation, err = storage.loadActivation(path)
    if not activation then
        return nil, err or "Not a valid BorrowBox activation backup"
    end
    local saved, save_err = storage.saveActivation(nil, activation)
    if not saved then return nil, save_err end
    return true
end

return Activation
