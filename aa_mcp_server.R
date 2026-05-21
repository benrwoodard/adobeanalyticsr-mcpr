#!/usr/bin/env Rscript
# Adobe Analytics MCP Server
#
# Exposes the adobeanalyticsr package as MCP tools over stdio (or HTTP), using
# the mcpr package. Designed to be launched by Claude Code via:
#
#   claude mcp add aa -- Rscript /absolute/path/to/aa_mcp_server.R
#
# Auth: defaults to OAuth Server-to-Server. Reads Sys.getenv("AW_AUTH_FILE")
# at startup. If that env var is not set or auth fails, the server still
# starts and tools will retry auth on first use. Set AW_AUTH_FILE,
# AW_COMPANY_ID, and (optionally) AW_REPORTSUITE_ID in your shell or the MCP
# server config.
#
# IMPORTANT: stdout is reserved for JSON-RPC frames. All logging must go to
# stderr via message().

suppressPackageStartupMessages({
  library(adobeanalyticsr)
  library(mcpr)
  library(jsonlite)
})

log_stderr <- function(...) message("[aa-mcp] ", ...)

# Best-effort startup auth. Errors are reported on stderr and swallowed so the
# server still starts (Claude Code does not surface stderr until a tool call).
tryCatch(
  {
    auth_file <- Sys.getenv("AW_AUTH_FILE")
    auth_type <- Sys.getenv("AW_AUTH_TYPE", unset = "s2s")
    if (nzchar(auth_file)) {
      aw_auth_with(auth_type)
      aw_auth(path = auth_file)
      log_stderr("Authenticated with Adobe Analytics (", auth_type, ") at startup.")
    } else {
      log_stderr("AW_AUTH_FILE not set; tools will fail until auth is configured.")
    }
  },
  error = function(e) log_stderr("Startup auth failed: ", conditionMessage(e))
)

# ---------------------------------------------------------------------------
# Handler helpers
# ---------------------------------------------------------------------------

# Convert an arbitrary R value into a response_text with JSON content. Falls
# back to printed output when JSON encoding fails (e.g. for unsupported types).
json_response <- function(x) {
  txt <- tryCatch(
    jsonlite::toJSON(
      x,
      dataframe = "rows",
      auto_unbox = TRUE,
      pretty = TRUE,
      null = "null",
      na = "null",
      force = TRUE
    ),
    error = function(e) paste(capture.output(print(x)), collapse = "\n")
  )
  mcpr::response_text(as.character(txt))
}

# Pull arguments out of the MCP `input` list, dropping NULLs so the
# adobeanalyticsr function's own defaults apply. Array inputs arrive as R
# lists; flatten them to atomic vectors. Names listed in `as_date` are
# converted to Date.
prepare_args <- function(input, as_date = character(0)) {
  args <- list()
  for (nm in names(input)) {
    val <- input[[nm]]
    if (is.null(val)) next
    if (nm %in% as_date) {
      val <- as.Date(unlist(val))
    } else if (is.list(val)) {
      val <- unlist(val)
    }
    args[[nm]] <- val
  }
  args
}

# Build a handler that forwards MCP args to an adobeanalyticsr function and
# returns JSON.
make_handler <- function(fn, as_date = character(0)) {
  force(fn); force(as_date)
  function(input) {
    args <- prepare_args(input, as_date = as_date)
    result <- do.call(fn, args)
    json_response(result)
  }
}

# Parse a JSON string argument back into an R list. Returns NULL if input is
# NULL/empty so adobeanalyticsr's default kicks in.
parse_json_arg <- function(s) {
  if (is.null(s) || !nzchar(s)) return(NULL)
  jsonlite::fromJSON(s, simplifyVector = FALSE)
}

# ---------------------------------------------------------------------------
# Common reusable properties
# ---------------------------------------------------------------------------

prop_debug <- function() {
  property_boolean(
    "Debug",
    "If TRUE, adobeanalyticsr logs the underlying API request/response to stderr."
  )
}

prop_locale <- function() {
  property_string("Locale", "Locale code, e.g. 'en_US'. Default 'en_US'.")
}

prop_company_id <- function() {
  property_string(
    "Company ID",
    "Adobe Analytics company id. Falls back to env var AW_COMPANY_ID."
  )
}

prop_rsid <- function() {
  property_string(
    "Report suite ID",
    "Report suite id. Falls back to env var AW_REPORTSUITE_ID."
  )
}

prop_string_array <- function(title, description, ...) {
  property_array(
    title, description,
    items = property_string(title, description),
    ...
  )
}

# ---------------------------------------------------------------------------
# Tool: aw_get_me
# ---------------------------------------------------------------------------

tool_get_me <- new_tool(
  name = "aw_get_me",
  description = "Get the authenticated user's Adobe Analytics discovery info, including the company IDs they have access to. Useful as a connectivity check.",
  input_schema = schema(properties = list(
    req_path = property_string("Request path", "Discovery endpoint path. Default 'discovery/me'.")
  )),
  handler = make_handler(get_me)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_reportsuites
# ---------------------------------------------------------------------------

tool_get_reportsuites <- new_tool(
  name = "aw_get_reportsuites",
  description = "List Adobe Analytics report suites the user has access to. Returns rsids and metadata.",
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    rsids = prop_string_array("Report suite IDs", "Filter to specific rsids."),
    rsidContains = property_string("RSID contains", "Filter to rsids whose id contains this substring."),
    limit = property_number("Limit", "Results per page. Default 10.", integer = TRUE),
    page = property_number("Page", "Zero-based page number. Default 0.", integer = TRUE),
    expansion = prop_string_array(
      "Expansion fields",
      "Extra metadata fields, e.g. name, parentRsid, currency, calendarType, timezoneZoneinfo."
    ),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_reportsuites)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_dimensions
# ---------------------------------------------------------------------------

tool_get_dimensions <- new_tool(
  name = "aw_get_dimensions",
  description = "List dimensions available in a report suite. rsid falls back to env var AW_REPORTSUITE_ID if not provided.",
  input_schema = schema(properties = list(
    rsid = prop_rsid(),
    locale = prop_locale(),
    segmentable = property_boolean("Segmentable", "Only return segmentable dimensions. Default FALSE."),
    reportable = property_boolean("Reportable", "Only return reportable dimensions. Default FALSE."),
    classifiable = property_boolean("Classifiable", "Only return classifiable dimensions. Default FALSE."),
    expansion = prop_string_array(
      "Expansion fields",
      "Extra metadata fields, e.g. tags, allowedForReporting, categories."
    ),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_dimensions)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_metrics
# ---------------------------------------------------------------------------

tool_get_metrics <- new_tool(
  name = "aw_get_metrics",
  description = "List standard (non-calculated) metrics available in a report suite. rsid falls back to env var AW_REPORTSUITE_ID if not provided.",
  input_schema = schema(properties = list(
    rsid = prop_rsid(),
    locale = prop_locale(),
    segmentable = property_string("Segmentable", "Filter by segmentable. Default 'NULL' (no filter)."),
    expansion = prop_string_array(
      "Expansion fields",
      "Extra metadata fields, e.g. tags, allocation, precision, categories."
    ),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_metrics)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_calculatedmetrics
# ---------------------------------------------------------------------------

tool_get_calculatedmetrics <- new_tool(
  name = "aw_get_calculatedmetrics",
  description = "List calculated metrics. Use the returned IDs in aw_freeform_table metrics arg.",
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    rsids = prop_string_array("Report suite IDs", "Filter to calculated metrics tied to these rsids."),
    ownerId = property_string("Owner ID", "Filter to metrics owned by this user id."),
    filterByIds = prop_string_array("Filter by IDs", "Only include these calculated metric ids."),
    toBeUsedInRsid = property_string("To be used in RSID", "Rsid that compatibility/permissions are computed against."),
    locale = prop_locale(),
    name = property_string("Name contains", "Filter to metrics whose name contains this string."),
    tagNames = prop_string_array("Tag names", "Filter to metrics tagged with these names."),
    favorite = property_boolean("Favorite", "Only return favorites if TRUE."),
    approved = property_boolean("Approved", "Only return approved metrics if TRUE."),
    limit = property_number("Limit", "Results per page. Default 1000.", integer = TRUE),
    page = property_number("Page", "Zero-based page number. Default 0.", integer = TRUE),
    sortDirection = property_enum("Sort direction", "Sort direction.", values = c("ASC", "DESC")),
    sortProperty = property_string("Sort property", "Sort property, e.g. 'id', 'name', 'modified_date'."),
    expansion = prop_string_array(
      "Expansion fields",
      "Extra metadata fields, e.g. definition, ownerFullName, modified, tags, reportSuiteName, usageSummary."
    ),
    includeType = property_enum(
      "Include type",
      "Which metrics to include.",
      values = c("all", "shared", "templates", "unauthorized", "deleted", "internal", "curatedItem")
    ),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_calculatedmetrics)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_segments
# ---------------------------------------------------------------------------

tool_get_segments <- new_tool(
  name = "aw_get_segments",
  description = "Paginated list of Adobe Analytics segments.",
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    rsids = prop_string_array("Report suite IDs", "Filter to segments tied to these rsids."),
    segmentFilter = prop_string_array("Segment filter", "Filter to specific segment ids."),
    locale = prop_locale(),
    name = property_string("Name contains", "Filter to segments whose name contains this string."),
    tagNames = prop_string_array("Tag names", "Filter to segments tagged with these names."),
    filterByPublishedSegments = property_enum(
      "Filter by published segments",
      "Filter by published state.",
      values = c("all", "true", "false")
    ),
    limit = property_number("Limit", "Results per page. Default 10.", integer = TRUE),
    page = property_number("Page", "Zero-based page number. Default 0.", integer = TRUE),
    sortDirection = property_enum("Sort direction", "Sort direction.", values = c("ASC", "DESC")),
    sortProperty = property_string("Sort property", "Sort property, e.g. 'id', 'name', 'modified_date'."),
    expansion = prop_string_array(
      "Expansion fields",
      "Extra metadata fields, e.g. definition, modified, ownerFullName, tags, sharesFullName, approved, favorite."
    ),
    includeType = property_enum(
      "Include type",
      "Which segments to include.",
      values = c("all", "shared", "templates", "deleted", "internal")
    ),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_segments)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_projects
# ---------------------------------------------------------------------------

tool_get_projects <- new_tool(
  name = "aw_get_projects",
  description = "Paginated list of Analysis Workspace projects.",
  input_schema = schema(properties = list(
    includeType = property_enum(
      "Include type",
      "Which to include.",
      values = c("all", "shared")
    ),
    expansion = prop_string_array(
      "Expansion fields",
      "Extra metadata fields, e.g. shares, tags, accessLevel, modified, externalReferences, definition."
    ),
    locale = prop_locale(),
    limit = property_number("Limit", "Results per page. Default 1000.", integer = TRUE),
    page = property_number("Page", "Zero-based page number. Default 0.", integer = TRUE),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_projects)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_project_config
# ---------------------------------------------------------------------------

tool_get_project_config <- new_tool(
  name = "aw_get_project_config",
  description = "Retrieve a single project's configuration JSON.",
  input_schema = schema(properties = list(
    projectId = property_string("Project ID", "Project id to retrieve.", required = TRUE),
    expansion = prop_string_array(
      "Expansion fields",
      "Extra metadata fields, e.g. shares, tags, accessLevel, modified, externalReferences, definition."
    ),
    locale = prop_locale(),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_project_config)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_tags
# ---------------------------------------------------------------------------

tool_get_tags <- new_tool(
  name = "aw_get_tags",
  description = "List tags. Optionally filter to a component (e.g. a single segment or calculated metric).",
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    componentId = property_string("Component ID", "Filter to a single component id."),
    componentType = property_enum(
      "Component type",
      "Component type to filter by.",
      values = c("segment", "calculatedMetric", "project", "dateRange", "metric", "dimension", "virtualReportSuite", "scheduledJob", "alert")
    ),
    tagNames = prop_string_array("Tag names", "Filter to these tag names."),
    limit = property_number("Limit", "Results per page. Default 1000.", integer = TRUE),
    page = property_number("Page", "Zero-based page number. Default 0.", integer = TRUE),
    debug = prop_debug()
  )),
  handler = make_handler(aw_get_tags)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_users
# ---------------------------------------------------------------------------

tool_get_users <- new_tool(
  name = "aw_get_users",
  description = "List Adobe Analytics users in the company.",
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    limit = property_number("Limit", "Results per page. Default 10.", integer = TRUE),
    page = property_number("Page", "Zero-based page number. Default 0.", integer = TRUE)
  )),
  handler = make_handler(get_users)
)

# ---------------------------------------------------------------------------
# Tool: aw_get_usage_logs
# ---------------------------------------------------------------------------

tool_get_usage_logs <- new_tool(
  name = "aw_get_usage_logs",
  description = "Retrieve Adobe Analytics usage logs filtered by date, user, IP, rsid, or event type.",
  input_schema = schema(properties = list(
    startDate = property_string("Start date", "ISO date YYYY-MM-DD. Default 91 days ago."),
    endDate = property_string("End date", "ISO date YYYY-MM-DD. Default yesterday."),
    login = property_string("Login", "Filter to a user login."),
    ip = property_string("IP address", "Filter to an IP address."),
    rsid = property_string("Report suite ID", "Filter to a specific rsid."),
    eventType = property_string("Event type", "Filter to an event type id."),
    event = property_string("Event", "Filter to an event id."),
    limit = property_number("Limit", "Results per page. Default 100.", integer = TRUE),
    page = property_number("Page", "Zero-based page number. Default 0.", integer = TRUE),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = make_handler(get_usage_logs, as_date = c("startDate", "endDate"))
)

# ---------------------------------------------------------------------------
# Tool: aw_get_cm_functions
# ---------------------------------------------------------------------------

tool_get_cm_functions <- new_tool(
  name = "aw_get_cm_functions",
  description = "List the catalogue of functions available for calculated metric formulas (e.g. col-sum, col-max, mean, variance).",
  input_schema = schema(properties = list(
    id = property_string("Function ID", "Retrieve a single function by id. Omit to list all."),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = make_handler(get_cm_functions)
)

# ---------------------------------------------------------------------------
# Tool: aw_freeform_table
# ---------------------------------------------------------------------------

tool_freeform_table <- new_tool(
  name = "aw_freeform_table",
  description = paste(
    "Run an Adobe Analytics Freeform Table report and return rows as JSON. The order of `dimensions` matters for performance:",
    "the first dimension is queried first, then each value is broken down by the next dimension (one API call per value),",
    "so put dimensions with fewer unique values first when possible. Use `top` to cap rows per breakdown level",
    "(e.g. top=[0, 5] = all of the first dimension's values, top-5 of the second).",
    "`date_range` is a 2-element array of ISO dates [start, end]. Defaults to the last 30 days.",
    "`metrics` and `dimensions` should be ids from aw_get_metrics, aw_get_calculatedmetrics, and aw_get_dimensions.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    rsid = prop_rsid(),
    date_range = property_array(
      "Date range",
      "Two ISO date strings: [start, end]. Default: last 30 days.",
      items = property_string("Date", "ISO date YYYY-MM-DD."),
      min_items = 2, max_items = 2
    ),
    dimensions = prop_string_array(
      "Dimensions",
      "Dimension ids. Order affects performance heavily — see tool description."
    ),
    metrics = prop_string_array("Metrics", "Metric ids (regular or calculated)."),
    top = property_array(
      "Top",
      "Per-level cap. Single value caps every level; a vector caps each breakdown. Use 0 in the first slot when the first dim is a daterange to return all date buckets.",
      items = property_number("N", "Row cap.", integer = TRUE)
    ),
    page = property_number("Page", "Zero-based page used with `top`. Default 0.", integer = TRUE),
    filterType = property_string("Filter type", "Currently only 'breakdown' is supported."),
    segmentId = prop_string_array("Segment IDs", "One or more segment ids ANDed together."),
    metricSort = prop_string_array("Metric sort", "'asc' or 'desc' per metric. Default 'desc'."),
    include_unspecified = property_boolean("Include unspecified", "Include the 'Unspecified (None)' bucket. Default TRUE."),
    search = prop_string_array(
      "Search",
      "Per-dimension search filter strings (case-insensitive). Operators: AND, OR, NOT, MATCH, CONTAINS, BEGINS-WITH, ENDS-WITH. Default operator CONTAINS."
    ),
    prettynames = property_boolean("Pretty names", "Use UI-style column names instead of API ids. Default FALSE."),
    debug = prop_debug(),
    check_components = property_boolean("Check components", "Validate metric/dimension ids before query. Default TRUE.")
  )),
  handler = make_handler(aw_freeform_table, as_date = "date_range")
)

# ---------------------------------------------------------------------------
# Tool: aw_anomaly_report
# ---------------------------------------------------------------------------

tool_anomaly_report <- new_tool(
  name = "aw_anomaly_report",
  description = paste(
    "Run an Adobe Analytics anomaly detection report for one or more metrics over a date range.",
    "Returns per-granularity observed values plus expected upper/lower bounds and an anomaly flag.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    rsid = prop_rsid(),
    date_range = property_array(
      "Date range",
      "Two ISO date strings: [start, end]. Default: last ~31 days.",
      items = property_string("Date", "ISO date YYYY-MM-DD."),
      min_items = 2, max_items = 2
    ),
    metrics = prop_string_array("Metrics", "Metric ids to evaluate.", required = TRUE),
    granularity = property_enum(
      "Granularity",
      "Time granularity for the anomaly model.",
      values = c("hour", "day", "week", "month")
    ),
    segmentId = property_string("Segment ID", "Optional segment id to apply."),
    quickView = property_boolean("Quick view", "Return only the most recent anomaly. Default FALSE."),
    anomalyDetection = property_boolean("Anomaly detection", "Toggle anomaly detection. Default TRUE."),
    countRepeatInstances = property_boolean("Count repeat instances", "Default TRUE."),
    debug = prop_debug()
  )),
  handler = make_handler(aw_anomaly_report, as_date = "date_range")
)

# ---------------------------------------------------------------------------
# Tool: aw_segment_table
# ---------------------------------------------------------------------------

tool_segment_table <- new_tool(
  name = "aw_segment_table",
  description = paste(
    "Run a report broken down by one or more segments (instead of dimensions).",
    "Useful for comparing metric values across segments side-by-side.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    company_id = prop_company_id(),
    rsid = prop_rsid(),
    segmentRsids = prop_string_array(
      "Segment rsids",
      "Rsids associated with the segments being compared.",
      required = TRUE
    ),
    date_range = property_array(
      "Date range",
      "Two ISO date strings: [start, end]. Default: last 30 days.",
      items = property_string("Date", "ISO date YYYY-MM-DD."),
      min_items = 2, max_items = 2
    ),
    metrics = prop_string_array("Metrics", "Metric ids. Default 'visits' + 'visitors'."),
    globalSegment = prop_string_array("Global segment", "Global segment id(s) applied to every row."),
    segmentIds = prop_string_array("Segment IDs", "Segment ids to compare as rows."),
    debug = prop_debug()
  )),
  handler = make_handler(aw_segment_table, as_date = "date_range")
)

# ---------------------------------------------------------------------------
# Tool: aw_workspace_report
# ---------------------------------------------------------------------------

tool_workspace_report <- new_tool(
  name = "aw_workspace_report",
  description = paste(
    "POST a raw Workspace report request body to /reports and return the response.",
    "Use when you have a request body captured from the Workspace Debugger and want the exact same data.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    req_body = property_string("Request body", "JSON request body for the Workspace report.", required = TRUE),
    company_id = prop_company_id()
  )),
  handler = function(input) {
    args <- list(req_body = input$req_body)
    if (!is.null(input$company_id)) args$company_id <- input$company_id
    result <- do.call(aw_workspace_report, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: seg_rule
# ---------------------------------------------------------------------------

tool_seg_rule <- new_tool(
  name = "seg_rule",
  description = paste(
    "Build a single rule (predicate) for an Adobe Analytics segment. Returns the rule as a JSON object",
    "that can be passed to seg_con, seg_seq, or seg_build via their respective JSON args.",
    "Exactly one of `dimension` or `metric` must be specified.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    dimension = property_string("Dimension ID", "Dimension id (mutually exclusive with metric)."),
    metric = property_string("Metric ID", "Metric id (mutually exclusive with dimension)."),
    verb = property_string("Verb", "The verb (operator). See seg_verbs tool for all options.", required = TRUE),
    object = property_string("Object", "The value(s) the rule compares against. JSON-encode arrays if needed."),
    description = property_string("Description", "Optional internal description."),
    is_distinct = property_boolean("Is distinct", "Filter by distinct count within a dimension. Default FALSE."),
    attribution = property_enum("Attribution", "Attribution model.", values = c("repeating", "instance", "nonrepeating")),
    attribution_context = property_enum("Attribution context", "Context for nonrepeating attribution.", values = c("visitors", "visits")),
    validate = property_boolean("Validate", "Validate metric/dimension against the rsid. Default FALSE."),
    rsid = prop_rsid(),
    company_id = prop_company_id()
  )),
  handler = function(input) {
    # `object` may be a scalar or a JSON-encoded array — try to parse as JSON first.
    obj <- input$object
    if (!is.null(obj) && nzchar(obj)) {
      parsed <- tryCatch(jsonlite::fromJSON(obj), error = function(e) NULL)
      if (!is.null(parsed)) obj <- parsed
    }
    args <- prepare_args(input)
    if (!is.null(obj)) args$object <- obj
    result <- do.call(seg_rule, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: seg_con
# ---------------------------------------------------------------------------

tool_seg_con <- new_tool(
  name = "seg_con",
  description = paste(
    "Combine one or more rules (from seg_rule) into a segment container.",
    "Returns a JSON list object suitable for seg_build's `containers` argument.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    context = property_enum("Context", "Level the segment operates on.", values = c("hits", "visits", "visitors")),
    conjunction = property_enum("Conjunction", "How rules combine.", values = c("and", "or")),
    rules = property_string(
      "Rules JSON",
      "JSON array of rule objects from seg_rule. Pass the JSON string directly.",
      required = TRUE
    ),
    exclude = property_boolean("Exclude", "Negate the container. Default FALSE.")
  )),
  handler = function(input) {
    rules <- parse_json_arg(input$rules)
    args <- list(rules = rules)
    if (!is.null(input$context)) args$context <- input$context
    if (!is.null(input$conjunction)) args$conjunction <- input$conjunction
    if (!is.null(input$exclude)) args$exclude <- input$exclude
    result <- do.call(seg_con, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: seg_seq
# ---------------------------------------------------------------------------

tool_seg_seq <- new_tool(
  name = "seg_seq",
  description = paste(
    "Combine rules into a sequence container (ordered/unordered checkpoint sequence).",
    "Returns a JSON list object suitable for seg_build's `sequences` argument.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    context = property_enum("Context", "Sequence context.", values = c("hits", "visits", "visitors")),
    rules = property_string(
      "Rules JSON",
      "JSON array of rules (and/or seg_then objects) in checkpoint order.",
      required = TRUE
    ),
    sequence = property_enum(
      "Sequence type",
      "How items are evaluated.",
      values = c("in_order", "before", "after", "and", "or")
    ),
    exclude = property_boolean("Exclude", "Negate the sequence container. Default FALSE."),
    exclude_checkpoint = property_array(
      "Exclude checkpoint",
      "Indices of checkpoints to exclude (e.g. [2] excludes the 2nd rule).",
      items = property_number("Index", "Checkpoint index (1-based).", integer = TRUE)
    )
  )),
  handler = function(input) {
    rules <- parse_json_arg(input$rules)
    args <- list(rules = rules)
    if (!is.null(input$context)) args$context <- input$context
    if (!is.null(input$sequence)) args$sequence <- input$sequence
    if (!is.null(input$exclude)) args$exclude <- input$exclude
    if (!is.null(input$exclude_checkpoint)) args$exclude_checkpoint <- unlist(input$exclude_checkpoint)
    result <- do.call(seg_seq, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: seg_then
# ---------------------------------------------------------------------------

tool_seg_then <- new_tool(
  name = "seg_then",
  description = paste(
    "Create a time-restriction object ('then ... within/after N units') used between checkpoints in seg_seq.",
    "Returns a JSON list object that can be inserted into the rules array for seg_seq.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    limit = prop_string_array("Limit", "'within' (default) or 'after'. Length-1 or length-2 vector."),
    count = property_array(
      "Count",
      "Number of units. Length-1 or length-2.",
      items = property_number("N", "Count.", integer = TRUE)
    ),
    unit = prop_string_array(
      "Unit",
      "Time unit. One of: hit, visit, minute, hour, day, week, month, quarter, year (default)."
    )
  )),
  handler = make_handler(seg_then)
)

# ---------------------------------------------------------------------------
# Tool: seg_build
# ---------------------------------------------------------------------------

tool_seg_build <- new_tool(
  name = "seg_build",
  description = paste(
    "Compose rules, containers, and/or sequences into a complete Adobe Analytics segment.",
    "By default returns the segment JSON without creating it; set create_seg=TRUE to POST it.",
    "Exactly one of `rules`, `containers`, or `sequences` should be provided as a JSON array string.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    name = property_string("Name", "Segment display name.", required = TRUE),
    description = property_string("Description", "Segment description.", required = TRUE),
    containers = property_string("Containers JSON", "JSON array of container objects from seg_con."),
    rules = property_string("Rules JSON", "JSON array of rule objects from seg_rule."),
    sequences = property_string("Sequences JSON", "JSON array of sequence objects from seg_seq."),
    context = property_enum("Context", "Top-level container context.", values = c("hits", "visits", "visitors")),
    conjunction = property_enum("Conjunction", "How multiple items combine.", values = c("and", "or")),
    sequence = property_enum("Sequence type", "Only when sequences provided.", values = c("in_order", "before", "after")),
    sequence_context = property_enum("Sequence context", "Sub-container context for sequences.", values = c("hits", "visits", "visitors")),
    exclude = property_boolean("Exclude", "Negate the top-level container. Default FALSE."),
    create_seg = property_boolean("Create segment", "POST the segment to Adobe Analytics if TRUE. Default FALSE (return JSON only)."),
    tagNames = prop_string_array("Tag names", "Tags to apply when creating."),
    internal = property_boolean("Internal", "Mark as internal. Default FALSE."),
    rsid = prop_rsid(),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = function(input) {
    args <- list(
      containers = parse_json_arg(input$containers),
      rules = parse_json_arg(input$rules),
      sequences = parse_json_arg(input$sequences)
    )
    for (nm in c("name", "description", "context", "conjunction",
                 "sequence", "sequence_context", "exclude", "create_seg",
                 "tagNames", "internal", "rsid", "company_id", "debug")) {
      val <- input[[nm]]
      if (!is.null(val)) {
        if (nm == "tagNames" && is.list(val)) val <- unlist(val)
        args[[nm]] <- val
      }
    }
    result <- do.call(seg_build, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: seg_val
# ---------------------------------------------------------------------------

tool_seg_val <- new_tool(
  name = "seg_val",
  description = "Validate a segment JSON body against the Adobe Analytics segments/validate endpoint.",
  input_schema = schema(properties = list(
    segment_body = property_string("Segment body JSON", "The JSON-encoded segment definition to validate.", required = TRUE),
    rsid = prop_rsid(),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = function(input) {
    args <- list(segment_body = input$segment_body)
    for (nm in c("rsid", "company_id", "debug")) {
      val <- input[[nm]]
      if (!is.null(val)) args[[nm]] <- val
    }
    result <- do.call(seg_val, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: seg_verbs
# ---------------------------------------------------------------------------

tool_seg_verbs <- new_tool(
  name = "seg_verbs",
  description = "Return the catalogue of verbs (operators) available for use in seg_rule, with type/class/description.",
  input_schema = schema(properties = list(
    placeholder = property_string("Unused", "This tool takes no parameters; the field is ignored.")
  )),
  handler = function(input) {
    verbs <- tryCatch(adobeanalyticsr::seg_verbs, error = function(e) NULL)
    if (is.null(verbs)) {
      csv_path <- system.file("extdata", "seg_verbs.csv", package = "adobeanalyticsr")
      if (nzchar(csv_path)) verbs <- utils::read.csv(csv_path)
    }
    json_response(verbs)
  }
)

# ---------------------------------------------------------------------------
# Tool: cm_formula
# ---------------------------------------------------------------------------

tool_cm_formula <- new_tool(
  name = "cm_formula",
  description = paste(
    "Build a calculated-metric formula from a simple operator over two or more metrics.",
    "Returns the formula JSON to pass into cm_build's `formula` arg.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    operator = property_enum(
      "Operator",
      "Arithmetic operator across metrics.",
      values = c("divide", "multiply", "subtract", "add")
    ),
    metrics = prop_string_array("Metrics", "Metric ids the operator combines.", required = TRUE),
    seg_filters = prop_string_array("Segment filters", "Optional per-metric segment filter ids."),
    rsid = prop_rsid(),
    company_id = prop_company_id()
  )),
  handler = function(input) {
    args <- prepare_args(input)
    result <- do.call(cm_formula, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: cm_function
# ---------------------------------------------------------------------------

tool_cm_function <- new_tool(
  name = "cm_function",
  description = paste(
    "Wrap a single metric (and optional dimension) in a calculated-metric function such as col-sum, col-max,",
    "mean, variance. Use aw_get_cm_functions to list available `func` ids. Returns the function JSON for cm_build.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    func = property_string("Function ID", "Function id from aw_get_cm_functions, e.g. 'col-sum'."),
    metric = property_string("Metric", "Metric id the function operates on."),
    dimension = property_string("Dimension", "Optional dimension id for functions that take one."),
    seg_filter = property_string("Segment filter", "Optional segment id to scope the function."),
    rsid = prop_rsid(),
    company_id = prop_company_id()
  )),
  handler = make_handler(cm_function)
)

# ---------------------------------------------------------------------------
# Tool: cm_build
# ---------------------------------------------------------------------------

tool_cm_build <- new_tool(
  name = "cm_build",
  description = paste(
    "Assemble a calculated metric from a formula (from cm_formula or cm_function).",
    "By default returns the JSON without creating it; set create_cm=TRUE to POST it.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    name = property_string("Name", "Calculated metric display name.", required = TRUE),
    description = property_string("Description", "Description.", required = TRUE),
    formula = property_string("Formula JSON", "JSON formula object from cm_formula or cm_function.", required = TRUE),
    seg_filter = property_string("Segment filter", "Optional segment id to scope the entire metric."),
    polarity = property_enum("Polarity", "Direction considered good.", values = c("positive", "negative")),
    precision = property_number("Precision", "Decimal places to display (0-10). Default 0.", integer = TRUE),
    type = property_enum("Type", "Display format.", values = c("decimal", "percent", "currency", "time")),
    create_cm = property_boolean("Create calculated metric", "POST the calculated metric to Adobe Analytics if TRUE. Default FALSE."),
    tagNames = prop_string_array("Tag names", "Tags to apply when creating."),
    internal = property_boolean("Internal", "Mark as internal. Default FALSE."),
    rsid = prop_rsid(),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = function(input) {
    args <- list(formula = parse_json_arg(input$formula))
    for (nm in c("name", "description", "seg_filter", "polarity", "precision", "type",
                 "create_cm", "tagNames", "internal", "rsid", "company_id", "debug")) {
      val <- input[[nm]]
      if (!is.null(val)) {
        if (nm == "tagNames" && is.list(val)) val <- unlist(val)
        args[[nm]] <- val
      }
    }
    result <- do.call(cm_build, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: cm_val
# ---------------------------------------------------------------------------

tool_cm_val <- new_tool(
  name = "cm_val",
  description = "Validate a calculated-metric definition against the Adobe Analytics validate endpoint.",
  input_schema = schema(properties = list(
    definition = property_string("Definition JSON", "JSON-encoded calculated metric definition.", required = TRUE),
    locale = prop_locale(),
    migrating = property_boolean("Migrating", "Set TRUE when migrating legacy metrics. Default FALSE."),
    rsid = prop_rsid(),
    company_id = prop_company_id(),
    debug = prop_debug()
  )),
  handler = function(input) {
    args <- prepare_args(input)
    result <- do.call(cm_val, args)
    json_response(result)
  }
)

# ---------------------------------------------------------------------------
# Tool: aw_auth (manual reauth)
# ---------------------------------------------------------------------------

tool_aw_auth <- new_tool(
  name = "aw_auth",
  description = paste(
    "Force a new authentication using credentials from Sys.getenv('AW_AUTH_FILE').",
    "Normally not needed — startup auth and lazy token refresh handle this automatically.",
    sep = " "
  ),
  input_schema = schema(properties = list(
    type = property_enum("Auth type", "Authentication type.", values = c("s2s", "jwt", "oauth"))
  )),
  handler = function(input) {
    tryCatch(
      {
        auth_type <- if (!is.null(input$type)) input$type else Sys.getenv("AW_AUTH_TYPE", unset = "s2s")
        aw_auth_with(auth_type)
        auth_file <- Sys.getenv("AW_AUTH_FILE")
        if (nzchar(auth_file)) aw_auth(path = auth_file) else aw_auth()
        mcpr::response_text("Authenticated.")
      },
      error = function(e) mcpr::response_error(conditionMessage(e))
    )
  }
)

# ---------------------------------------------------------------------------
# Tool: aw_auth_with / aw_auth_path / aw_auth_name
# ---------------------------------------------------------------------------

tool_aw_auth_with <- new_tool(
  name = "aw_auth_with",
  description = "Get or set the adobeanalyticsr.auth_type option for the session. Pass no args to read current value.",
  input_schema = schema(properties = list(
    type = property_enum("Auth type", "Set the session auth type.", values = c("s2s", "jwt", "oauth"))
  )),
  handler = function(input) {
    val <- if (is.null(input$type)) aw_auth_with() else aw_auth_with(input$type)
    json_response(list(adobeanalyticsr.auth_type = val))
  }
)

tool_aw_auth_path <- new_tool(
  name = "aw_auth_path",
  description = "Get or set the adobeanalyticsr.auth_path option (directory for cached token).",
  input_schema = schema(properties = list(
    path = property_string("Path", "Directory path for the cached token.")
  )),
  handler = function(input) {
    val <- if (is.null(input$path)) aw_auth_path() else aw_auth_path(input$path)
    json_response(list(adobeanalyticsr.auth_path = val))
  }
)

tool_aw_auth_name <- new_tool(
  name = "aw_auth_name",
  description = "Get or set the adobeanalyticsr.auth_name option (filename for cached token).",
  input_schema = schema(properties = list(
    name = property_string("Name", "Filename for the cached token (default 'aa.oauth').")
  )),
  handler = function(input) {
    val <- if (is.null(input$name)) aw_auth_name() else aw_auth_name(input$name)
    json_response(list(adobeanalyticsr.auth_name = val))
  }
)

# ---------------------------------------------------------------------------
# Assemble and serve
# ---------------------------------------------------------------------------

server <- new_server(
  name = "aa-mcp",
  description = "MCP server exposing Adobe Analytics via the adobeanalyticsr R package.",
  version = "0.1.0"
)

tools <- list(
  tool_aw_auth,
  tool_aw_auth_with,
  tool_aw_auth_path,
  tool_aw_auth_name,
  tool_get_me,
  tool_get_reportsuites,
  tool_get_dimensions,
  tool_get_metrics,
  tool_get_calculatedmetrics,
  tool_get_segments,
  tool_get_projects,
  tool_get_project_config,
  tool_get_tags,
  tool_get_users,
  tool_get_usage_logs,
  tool_get_cm_functions,
  tool_freeform_table,
  tool_anomaly_report,
  tool_segment_table,
  tool_workspace_report,
  tool_seg_verbs,
  tool_seg_rule,
  tool_seg_con,
  tool_seg_seq,
  tool_seg_then,
  tool_seg_build,
  tool_seg_val,
  tool_cm_formula,
  tool_cm_function,
  tool_cm_build,
  tool_cm_val
)

for (tool in tools) {
  server <- add_capability(server, tool)
}

transport <- tolower(Sys.getenv("AA_MCP_TRANSPORT", "stdio"))

# mcpr's serve_io calls readLines("stdin", n=1) inside the loop, which on
# Windows Rscript reopens stdin each iteration and only ever reads the first
# line. Open the connection once and reuse it; otherwise behaves identically
# to mcpr::serve_io.
serve_io_persistent <- function(mcp) {
  con <- file("stdin", open = "r", blocking = TRUE)
  on.exit(close(con), add = TRUE)
  repeat {
    line <- readLines(con, n = 1, warn = FALSE)
    if (length(line) == 0) break
    response <- mcpr:::parse_request(line, mcp)
    if (!length(response)) next
    mcpr:::send(response, stdout())
  }
}

# mcpr::serve_http has bugs in its body-roundtrip and middleware shape. Drive
# ambiorix directly: read raw body, pass straight to parse_request, send
# response. ambiorix v3 renamed res$set_header to res$header — don't use
# middleware here (v3 swallows the request unless explicit forward semantics
# are used, and Claude Code over localhost doesn't need CORS headers).
serve_http_local <- function(mcp, port, path) {
  if (!requireNamespace("ambiorix", quietly = TRUE)) {
    stop("The 'ambiorix' package is required for HTTP transport")
  }
  app <- ambiorix::Ambiorix$new()
  app$post(path, function(req, res) {
    body <- tryCatch({
      bytes <- req$rook.input$read()
      if (length(bytes) == 0) "" else rawToChar(bytes)
    }, error = function(e) {
      log_stderr("read body error: ", conditionMessage(e))
      ""
    })
    if (!nzchar(body)) {
      res$set_status(400)
      res$send("Empty request body")
      return()
    }
    response <- tryCatch(
      mcpr:::parse_request(body, mcp),
      error = function(e) {
        log_stderr("parse_request error: ", conditionMessage(e))
        mcpr:::create_error(mcpr:::JSONRPC_PARSE_ERROR,
                            paste("Parse error:", conditionMessage(e)))
      }
    )
    if (is.null(response)) {
      res$set_status(204)
      res$send("")
      return()
    }
    res$header("Content-Type", "application/json")
    if (inherits(response, "jsonrpc_response") || inherits(response, "jsonrpc_error")) {
      res$send(mcpr:::to_json(response))
    } else {
      res$send(response)
    }
  })
  app$start(port = port)
  invisible()
}

if (transport == "http") {
  port <- as.integer(Sys.getenv("AA_MCP_PORT", "7576"))
  path <- Sys.getenv("AA_MCP_PATH", "/mcp")
  log_stderr("Registered ", length(tools), " tools. Listening on http://localhost:", port, path)
  serve_http_local(server, port = port, path = path)
} else {
  log_stderr("Registered ", length(tools), " tools. Listening on stdio.")
  serve_io_persistent(server)
}
