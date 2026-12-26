---@type dreamwork
local dreamwork = _G.dreamwork
if dreamwork == nil then return end

---@type dreamwork.std
local std = dreamwork.std

local prefix = "showstopper@0.3.0"

local logger = std.console.Logger( {
    title = prefix,
    color = std.color.fromRGB( 255, 180, 0 ),
    interpolation = false
} )

local string = std.string

local SteamID = std.steam.Identifier

local json = std.json

local RETRY_DELAY = 30
local REQUEST_TIMEOUT = 20
local CACHE_PATH = "showstopper.json"

--- Seconds between "still waiting" messages, and after which a request without any answer is started again.
local WAITING_DELAY = 5
local HUNG_DELAY = 40

local group_name = "unknown"

--- `nil` until a list is loaded from the url or from the disk cache.
---@type table<string, boolean> | nil
local steamids
local member_count = 0
local list_source = "not loaded"

local current_url = ""

--- Increased by every request, so late responses of older requests are ignored.
local request_id = 0
local is_fetching = false
local is_fresh = false
local request_time = 0
local last_error = "none"

---@param members string[]
---@param name string
---@param source string
local function setMembers( members, name, source )
    local result = {}
    for i = 1, #members, 1 do
        result[ members[ i ] ] = true
    end

    steamids, group_name = result, name
    member_count, list_source = #members, source
end

--- Loads the last successfully received list, used while the url is not available.
---@param url string
local function loadCache( url )
    local content = file.Read( CACHE_PATH, "DATA" )
    if content == nil then return end

    local success, data = pcall( json.deserialize, content )
    if not success or data == nil or data.url ~= url or data.members == nil or #data.members == 0 then return end

    setMembers( data.members, data.group, "disk cache" )
    logger:info( "READY: %d members of '%s' loaded from the disk cache, waiting for a fresh list.", member_count, group_name )
end

---@param body string
---@return string[] members
---@return string name
local function parse( body )
    local data = json.deserialize( body )
    local root = data ~= nil and data.memberList or nil
    if root == nil or root.members == nil or root.groupDetails == nil then
        error( "unexpected response format", 0 )
    end

    local members = root.members.steamID64
    if members == nil or #members == 0 then
        error( "member list is empty", 0 )
    end

    return members, root.groupDetails.groupName
end

--- Calls the callback once, with `true, members, name` or `false, reason`.
---
--- Uses the engine client: `chttp` and `reqwest` are answered only while the server ticks, and an empty server does not.
---@param url string
---@param callback fun( ok: boolean, members: string[] | string, name: string? )
local function fetch( url, callback )
    logger:info( "Fetching SteamIDs from '%s'", url )

    local is_done = false
    local function finish( ... )
        if is_done then return end
        is_done = true
        callback( ... )
    end

    local is_sent = HTTP( {
        method = "GET",
        url = url,
        timeout = REQUEST_TIMEOUT,
        success = function( code, body )
            if code ~= 200 then
                finish( false, "http status " .. code )
                return
            end

            finish( pcall( parse, body ) )
        end,
        failed = function( reason )
            finish( false, reason )
        end
    } )

    if is_sent == false then
        finish( false, "the request was not sent" )
    end
end

local function request()
    local url = current_url

    request_id = request_id + 1
    local id = request_id

    is_fetching = true
    request_time = SysTime()
    timer.Remove( "ShowStopper.Retry" )

    timer.Create( "ShowStopper.Waiting", WAITING_DELAY, 0, function()
        logger:info( "Still waiting for the member list, %d seconds passed.", math.floor( SysTime() - request_time ) )
    end )

    fetch( url, function( ok, members, name )
        if id ~= request_id then return end
        is_fetching = false
        timer.Remove( "ShowStopper.Waiting" )

        if not ok then
            last_error = tostring( members )
            logger:error( "Failed to update SteamIDs from '%s': '%s', next try in %d seconds.", url, tostring( members ), RETRY_DELAY )
            timer.Create( "ShowStopper.Retry", RETRY_DELAY, 1, request )
            return
        end

        is_fresh = true
        last_error = "none"
        setMembers( members, name, "url" )
        logger:info( "READY: %d members of '%s' loaded in %.2f seconds.", member_count, group_name, SysTime() - request_time )

        file.Write( CACHE_PATH, util.TableToJSON( { url = url, group = name, members = members } ) )
    end )
end

local function update( url )
    request_id = request_id + 1
    current_url = url
    is_fetching, is_fresh = false, false
    steamids, group_name = nil, "unknown"
    member_count, list_source, last_error = 0, "not loaded", "none"
    timer.Remove( "ShowStopper.Retry" )
    timer.Remove( "ShowStopper.Waiting" )

    if string.isEmpty( url ) then
        logger:warn( "SteamIDs not updated, 'showstopper_url' is empty!" )
        return
    end

    loadCache( url )
    request()
end

local showstopper_url = CreateConVar( "showstopper_url", "https://raw.githubusercontent.com/The-Alium/satellite/refs/heads/main/members.json", FCVAR_ARCHIVE, "The URL to fetch steamid's from." )

logger:info( "Loaded, the member list is requested on the first tick." )

-- the engine does not send http requests before the first tick
hook.Add( "Tick", "ShowStopper", function()
    hook.Remove( "Tick", "ShowStopper" )

    if current_url == "" then
        update( showstopper_url:GetString() )
    end
end )

cvars.AddChangeCallback( "showstopper_url", function( _, __, value )
    update( value )
end, "ShowStopper" )

hook.Add( "CheckPassword", "ShowStopper", function( player_steamid64, player_ip, server_password, client_password, player_name )
    -- timers do not run on a hibernating server, so a connecting player also restarts a failed or hung update
    local is_hung = is_fetching and SysTime() - request_time > HUNG_DELAY
    if is_hung then
        logger:warn( "No answer to the request for %d seconds, starting it again.", math.floor( SysTime() - request_time ) )
    end

    if not is_fresh and ( is_hung or not is_fetching ) and not string.isEmpty( current_url ) then
        request()
    end

    if steamids == nil then
        logger:warn( "Access denied to %s (%s) connected by IPv4: %s, the member list is not loaded yet!", SteamID.from64( player_steamid64 ):toSteam3(), player_name, player_ip )
        return false, string.format( "-/-> Not Ready Yet -/->\n\nSorry '%s' but '%s' has not loaded the list of Steam Group members yet.\nPlease try again in a minute.\n\n%s", player_name, cvars.String( "hostname", "unknown" ), prefix )
    end

    if steamids[ player_steamid64 ] then
        logger:info( "Access granted to %s (%s) connected by IPv4: %s", SteamID.from64( player_steamid64 ):toSteam3(), player_name, player_ip )
        return
    end

    logger:info( "Access denied to %s (%s) connected by IPv4: %s", SteamID.from64( player_steamid64 ):toSteam3(), player_name, player_ip )
    return false, string.format( "-/-> Access Denied -/->\n\nSorry '%s' but in order to connect to '%s' you must be a member of the Steam Group '%s'.\n\n%s", player_name, cvars.String( "hostname", "unknown" ), group_name, prefix )
end )

concommand.Add( "showstopper_status", function( ply )
    if ply:IsValid() then return end

    logger:info( "Members: %d, group: '%s', source: %s.", member_count, group_name, list_source )
    logger:info( "Url: '%s', request: %s, last error: '%s'.", current_url, is_fetching and string.format( "waiting for %d seconds", math.floor( SysTime() - request_time ) ) or "idle", last_error )
end, nil, "Prints the state of the Steam Group member list." )

concommand.Add( "showstopper_update", function( ply )
    if ply:IsValid() then return end
    update( showstopper_url:GetString() )
end, nil, "Loads the Steam Group member list again." )
