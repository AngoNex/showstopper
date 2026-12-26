---@type dreamwork
local dreamwork = _G.dreamwork
if dreamwork == nil then return end

---@type dreamwork.std
local std = dreamwork.std

local prefix = "showstopper@0.2.0"

local logger = std.console.Logger( {
    title = prefix,
    color = std.color.fromRGB( 255, 180, 0 ),
    interpolation = false
} )

local string = std.string

local futures = std.futures
local futures_run = futures.run

local http_get = std.http.client.get

local SteamID = std.steam.Identifier

local json = std.json

local RETRY_DELAY = 30
local REQUEST_TIMEOUT = 20
local CACHE_PATH = "showstopper.json"

local group_name = "unknown"

--- `nil` until a list is loaded from the url or from the disk cache.
---@type table<string, boolean> | nil
local steamids

local current_url = ""

--- Increased by every request, so late responses of older requests are ignored.
local request_id = 0
local is_fetching = false
local is_fresh = false

---@param members string[]
---@param name string
local function setMembers( members, name )
    local result = {}
    for i = 1, #members, 1 do
        result[ members[ i ] ] = true
    end

    steamids, group_name = result, name
end

--- Loads the last successfully received list, used while the url is not available.
---@param url string
local function loadCache( url )
    local content = file.Read( CACHE_PATH, "DATA" )
    if content == nil then return end

    local success, data = pcall( json.deserialize, content )
    if not success or data == nil or data.url ~= url or data.members == nil or #data.members == 0 then return end

    setMembers( data.members, data.group )
    logger:info( "Loaded %d members of '%s' from the cache.", #data.members, group_name )
end

---@param url string
---@return string[] members
---@return string name
---@async
local function fetch( url )
    logger:info( "Fetching SteamIDs from '%s'", url )

    local result = http_get( url, nil, REQUEST_TIMEOUT ):await()
    if result.status ~= 200 then
        error( "http status " .. tostring( result.status ), 0 )
    end

    local data = json.deserialize( result.body )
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

local function request()
    local url = current_url

    request_id = request_id + 1
    local id = request_id

    is_fetching = true
    timer.Remove( "ShowStopper.Retry" )

    futures_run( fetch, function( ok, members, name )
        if id ~= request_id then return end
        is_fetching = false

        if not ok then
            logger:error( "Failed to update SteamIDs from '%s': '%s', next try in %d seconds.", url, tostring( members ), RETRY_DELAY )
            timer.Create( "ShowStopper.Retry", RETRY_DELAY, 1, request )
            return
        end

        is_fresh = true
        setMembers( members, name )
        logger:info( "Received %d members from '%s'.", #members, group_name )

        file.Write( CACHE_PATH, util.TableToJSON( { url = url, group = name, members = members } ) )
    end, url )
end

local function update( url )
    request_id = request_id + 1
    current_url = url
    is_fetching, is_fresh = false, false
    steamids, group_name = nil, "unknown"
    timer.Remove( "ShowStopper.Retry" )

    if string.isEmpty( url ) then
        logger:warn( "SteamIDs not updated, 'showstopper_url' is empty!" )
        return
    end

    loadCache( url )
    request()
end

local showstopper_url = CreateConVar( "showstopper_url", "https://raw.githubusercontent.com/The-Alium/satellite/refs/heads/main/members.json", FCVAR_ARCHIVE, "The URL to fetch steamid's from." )

update( showstopper_url:GetString() )

cvars.AddChangeCallback( "showstopper_url", function( _, __, value )
    update( value )
end, "ShowStopper" )

hook.Add( "CheckPassword", "ShowStopper", function( player_steamid64, player_ip, server_password, client_password, player_name )
    -- timers do not run on a hibernating server, so a connecting player also restarts a failed update
    if not is_fresh and not is_fetching and not string.isEmpty( current_url ) then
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
