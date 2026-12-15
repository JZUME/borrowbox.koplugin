-- Optional ByteBooks ID (formerly Adobe ID) used for a named Adobe activation.
--
-- When saved, new Adobe activations sign in with this account instead of
-- anonymously, so loans are tied to the account rather than to this one
-- device. ByteBooks IDs replaced Adobe IDs in June 2026 and use Adobe's
-- existing "AdobeID" sign-in method.
--
-- Stored in plain text in the BorrowBox data directory, like the library
-- card number and PIN (see borrowbox.session):
--   adobe_account.json  { method, username, password }

local json = require("json")
local lfs = require("libs/libkoreader-lfs")
local storage = require("borrowbox.storage")

local AdobeAccount = {}

AdobeAccount.DEFAULT_METHOD = "AdobeID"

-- Adobe encodes each length in one byte.
local MAX_FIELD_LENGTH = 255

function AdobeAccount.getPath()
    return storage.getDataDirectory() .. "/adobe_account.json"
end

local function validField(value)
    return type(value) == "string" and value ~= "" and #value <= MAX_FIELD_LENGTH
        and not value:find("%z")
end

-- Returns { method, username, password } or nil when none is saved.
function AdobeAccount.load()
    local path = AdobeAccount.getPath()
    local attr = lfs.symlinkattributes(path)
    if not attr or attr.mode ~= "file" or attr.size > 65536 then return nil end
    local file = io.open(path, "rb")
    if not file then return nil end
    local contents = file:read("*a")
    file:close()
    local ok, data = pcall(json.decode, contents or "")
    if not ok or type(data) ~= "table" then return nil end
    if not validField(data.username) or not validField(data.password) then return nil end
    local method = validField(data.method) and data.method or AdobeAccount.DEFAULT_METHOD
    return { method = method, username = data.username, password = data.password }
end

function AdobeAccount.exists()
    return AdobeAccount.load() ~= nil
end

function AdobeAccount.save(username, password, method)
    if not validField(username) or not validField(password) then
        return nil, "Please enter your ByteBooks ID email and password (at most 255 characters each)."
    end
    method = method or AdobeAccount.DEFAULT_METHOD
    local ok_dir, dir_err = storage.ensureDataDirectory()
    if not ok_dir then return nil, dir_err end
    local ok, encoded = pcall(json.encode, {
        method = method,
        username = username,
        password = password,
    })
    if not ok then return nil, "Could not encode the ByteBooks ID" end
    return storage.writeFile(AdobeAccount.getPath(), encoded .. "\n")
end

function AdobeAccount.clear()
    local path = AdobeAccount.getPath()
    if lfs.attributes(path, "mode") == "file" then
        os.remove(path)
    end
    return true
end

return AdobeAccount
