local JSON = require("json")

local Loans = {}

local function validClient(client)
    return type(client) == "table"
        and type(client.config) == "table"
        and type(client.config.base_url) == "string"
        and type(client.get) == "function"
end

local function baseUrl(client)
    return (client.config.base_url:gsub("/+$", ""))
end

-- Extract the Next.js page state (`__NEXT_DATA__`) from a BorrowBox page.
function Loans.parseNextData(html)
    if type(html) ~= "string" then
        return nil, "Page did not contain a readable body"
    end

    local _, tag_end = html:find(
        "<script[^>]-id%s*=%s*['\"]__NEXT_DATA__['\"][^>]*>"
    )
    if not tag_end then
        return nil, "Could not find Next.js page data"
    end

    local closing_start = html:find("</script%s*>", tag_end + 1)
    if not closing_start then
        return nil, "Next.js page data script was not closed"
    end

    local decoded, data = pcall(JSON.decode, html:sub(tag_end + 1, closing_start - 1))
    if not decoded or type(data) ~= "table" then
        return nil, "Could not decode Next.js page data"
    end
    return data
end

local function fetchPage(client, path, what)
    local response, request_error = client:get(baseUrl(client) .. path, {
        ["accept"] = "text/html,application/xhtml+xml",
    })
    if not response then
        return nil, request_error or ("Could not retrieve " .. what)
    end
    if response.status_code ~= 200 then
        return nil, what .. " returned HTTP " .. tostring(response.status_code)
    end
    return Loans.parseNextData(response.body)
end

local ACTIVE_LOANS_KEY = "activeLoansAndReserves"

-- A loan record as the My Loans page has it: an id and a product.
local function looksLikeLoan(value)
    return type(value) == "table" and value.id ~= nil and type(value.product) == "table"
end

-- An array whose entries are loan records. An empty array only counts
-- when `allow_empty` is set, because many unrelated lists are empty.
local function isLoanList(value, allow_empty)
    if type(value) ~= "table" then return false end
    if value[1] == nil then
        return allow_empty and next(value) == nil
    end
    for _i, item in ipairs(value) do
        if not looksLikeLoan(item) then return false end
    end
    return true
end

local function queryName(query)
    local key = type(query) == "table" and query.queryKey
    if type(key) == "table" then key = key[1] end
    return type(key) == "string" and key or nil
end

-- Describe the page data's shape for the log: key names only, never
-- values, so no titles or account details are written.
local function describeShape(data, queries)
    local function keys(t)
        local names = {}
        if type(t) == "table" then
            for k in pairs(t) do names[#names + 1] = tostring(k) end
        end
        table.sort(names)
        return table.concat(names, ",")
    end
    local page_props = type(data) == "table" and type(data.props) == "table" and data.props.pageProps
    local parts = {
        "page=" .. tostring(type(data) == "table" and data.page or "?"),
        "pageProps={" .. keys(page_props) .. "}",
    }
    if type(queries) == "table" then
        local names = {}
        for _i, query in ipairs(queries) do
            local state = type(query) == "table" and query.state
            local qdata = type(state) == "table" and state.data
            names[#names + 1] = tostring(queryName(query) or "?")
                .. "(" .. tostring(type(state) == "table" and state.status or "?")
                .. ";data={" .. (type(qdata) == "table" and keys(qdata) or type(qdata)) .. "})"
        end
        parts[#parts + 1] = "queries=[" .. table.concat(names, " ") .. "]"
    else
        parts[#parts + 1] = "queries=none"
    end
    return table.concat(parts, " ")
end

-- Search the whole page data for the first list of loan records.
local function findLoanList(value, depth, seen)
    if type(value) ~= "table" or depth > 12 or seen[value] then return nil end
    seen[value] = true
    if value[1] ~= nil and isLoanList(value) then return value end
    for _k, child in pairs(value) do
        local found = findLoanList(child, depth + 1, seen)
        if found then return found end
    end
end

-- Find the active loans in the My Loans page data. Returns the loan list
-- (possibly empty) and how it was found, or nil.
function Loans.extractActiveLoans(data)
    local page_props = type(data) == "table" and type(data.props) == "table" and data.props.pageProps
    local dehydrated = type(page_props) == "table" and page_props.dehydratedState
    local queries = type(dehydrated) == "table" and dehydrated.queries or nil
    if type(queries) ~= "table" then queries = nil end

    if queries then
        -- The query the website has always used.
        for _i, query in ipairs(queries) do
            if queryName(query) == ACTIVE_LOANS_KEY then
                local query_data = type(query.state) == "table" and query.state.data
                local loans = type(query_data) == "table" and query_data.loans
                if type(loans) == "table" then
                    return loans, ACTIVE_LOANS_KEY
                end
            end
        end
        -- A renamed query: one whose name mentions loans and that holds a
        -- list of loan records (or an empty list).
        for _i, query in ipairs(queries) do
            local name = queryName(query)
            if name and name:lower():find("loan", 1, true) then
                local query_data = type(query.state) == "table" and query.state.data
                if type(query_data) == "table" then
                    if isLoanList(query_data.loans, true) then
                        return query_data.loans, name
                    end
                    if isLoanList(query_data, false) then
                        return query_data, name
                    end
                end
            end
        end
    end

    -- Anywhere else on the page, as long as it is clearly loan records.
    local found = findLoanList(page_props, 0, {})
    if found then return found, "page data search" end
    return nil, describeShape(data, queries)
end

function Loans.getActiveLoans(client)
    if not validClient(client) then
        return nil, "Invalid BorrowBox client"
    end

    local data, err = fetchPage(client, "/home/my-loans", "My Loans page")
    if not data then return nil, err end

    local logger = require("logger")
    local loans, how = Loans.extractActiveLoans(data)
    if loans then
        if how ~= ACTIVE_LOANS_KEY then
            logger.info("[BorrowBox] active loans found via fallback:", how)
        end
        return loans
    end

    logger.warn("[BorrowBox] My Loans page structure:", how)
    return nil, "Could not find active loans in the My Loans page. "
        .. "BorrowBox may have changed its website; the page structure was written to KOReader's log (crash.log)."
end

-- Plain-text description helpers for menus.
function Loans.title(loan)
    local product = type(loan) == "table" and loan.product
    local title = type(product) == "table" and product.title
    if type(title) ~= "string" or title == "" then
        return "Untitled loan"
    end
    return title
end

function Loans.authors(loan)
    local product = type(loan) == "table" and loan.product
    local names = {}
    if type(product) == "table" and type(product.authors) == "table" then
        for _, author in ipairs(product.authors) do
            if type(author) == "table" and type(author.name) == "string" then
                names[#names + 1] = author.name
            end
        end
    end
    return table.concat(names, ", ")
end

-- Only Adobe-protected (ACSM) eBooks can be fulfilled on-device.
function Loans.isDownloadable(loan)
    local product = type(loan) == "table" and loan.product
    if type(product) ~= "table" or loan.id == nil then
        return false, "Missing loan details"
    end
    local format = type(product.format) == "string" and product.format:lower() or ""
    if format ~= "epub" and format ~= "pdf" then
        return false, "Not an eBook (" .. tostring(product.format) .. ")"
    end
    if product.downloadProtection ~= nil and product.downloadProtection ~= "encryptedAcs" then
        return false, "Unsupported protection: " .. tostring(product.downloadProtection)
    end
    return true
end

-- Read the loan access page and return the ACSM URL.
function Loans.getDownloadInfo(client, loan_id)
    if not validClient(client) then
        return nil, "Invalid BorrowBox client"
    end
    local id = tostring(loan_id or "")
    if not id:match("^[%w_%-]+$") then
        return nil, "Invalid loan ID"
    end

    local data, err = fetchPage(client, "/home/my-loans/access/" .. id, "Loan access page")
    if not data then return nil, err end

    local page_props = data.props and data.props.pageProps
    local access_info = type(page_props) == "table" and page_props.accessInfo
    if type(access_info) ~= "table" then
        return nil, "Loan access information is unavailable. The loan may have been returned."
    end

    local info = access_info.downloadInfo
    if type(info) ~= "table" then
        return nil, "No download information is available for this loan"
    end
    if info.type ~= "EBookDownloadLink" then
        return nil, "Unsupported download type: " .. tostring(info.type)
    end
    if type(info.acsUrl) ~= "string" or not info.acsUrl:match("^https://") then
        return nil, "No ACSM download URL found"
    end

    return {
        acs_url = info.acsUrl,
        product_id = info.productId,
    }
end

-- Fetch the ACSM document and write it to `output_path`.
function Loans.downloadAcsm(client, acs_url, output_path)
    local response, err = client:fetchExternal(acs_url, {
        ["accept"] = "application/vnd.adobe.adept+xml, */*",
    })
    if not response then
        return nil, err or "ACSM download failed"
    end
    if response.status_code ~= 200 then
        return nil, "ACSM download returned HTTP " .. tostring(response.status_code)
    end
    local body = response.body
    if type(body) ~= "string" or not body:sub(1, 4096):find("<fulfillmentToken", 1, true) then
        return nil, "Download did not return a valid ACSM file"
    end

    local temp_path = output_path .. ".part"
    local file, open_err = io.open(temp_path, "wb")
    if not file then
        return nil, "Could not write ACSM file: " .. tostring(open_err)
    end
    local written = file:write(body)
    file:close()
    if not written or not os.rename(temp_path, output_path) then
        os.remove(temp_path)
        return nil, "Could not save ACSM file"
    end
    return output_path
end

return Loans
