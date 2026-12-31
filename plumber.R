# ElicitSurvey FHHS Pedigree API
#
# This Plumber API provides endpoints for generating family pedigree diagrams
# from structured data files. It uses the Pedixplorer package to create visual
# representations of family trees with cancer diagnosis information.

library(plumber)
library(Pedixplorer)

#* @apiTitle ElicitSurvey FHHS Pedixplorer API
#* @apiDescription ElicitSurvey FHHS pedigree rendering with Pedixplorer

# A pedigree file is a few kilobytes. A request body over this many bytes is refused with
# 413 (plumber 1.1.0 or later; ci/smoke.sh checks that the installed plumber honors it).
options(plumber.maxRequestSize = 1e6)

# The most people one pedigree may have; a larger one is refused with 413 before it is laid out.
# A family history is a few dozen people at most.
max_pedigree_rows <- 500L

# The image's version, from the build (Dockerfile ARG VERSION); "dev" for a local build.
pedigree_version <- Sys.getenv("PEDIGREE_VERSION", unset = "dev")

# The service token: the value a caller presents as "Authorization: Bearer <token>".
# It is read once, here, and removed from the environment; it is never printed.
service_token_variable <- "ELICIT_SERVICE_TOKEN"
service_token_min_length <- 32L
service_token <- trimws(Sys.getenv(service_token_variable, unset = ""))
Sys.unsetenv(service_token_variable)

service_token_length <- nchar(service_token, type = "chars", allowNA = TRUE)
if (nzchar(service_token) && (is.na(service_token_length) || service_token_length < service_token_min_length)) {
  # Names the variable and the length required, never the value or its length
  stop(
    service_token_variable, " must be at least ", service_token_min_length,
    " characters long; refusing to start.",
    call. = FALSE
  )
}
if (!nzchar(service_token)) {
  message(
    "WARNING: ", service_token_variable, " is not set; every request except /healthz ",
    "is answered with 503 until it is."
  )
}

# R has no constant-time comparison, and == stops at the first differing byte. Both values
# are therefore reduced to HMAC-SHA-256 digests under a key drawn once per process, and the
# digests are compared over their whole length.
service_token_compare_key <- sodium::random(32)

service_token_digest <- function(value) {
  sodium::sha256(charToRaw(enc2utf8(value)), key = service_token_compare_key)
}

service_token_matches <- function(presented) {
  difference <- xor(service_token_digest(presented), service_token_digest(service_token))
  sum(as.integer(difference)) == 0L
}

# The token of an "Authorization: Bearer <token>" header, or NULL for anything else
bearer_token <- function(header) {
  if (is.null(header) || length(header) != 1L || is.na(header)) {
    return(NULL)
  }
  match <- regmatches(header, regexec("^[Bb][Ee][Aa][Rr][Ee][Rr] +([^ ]+) *$", header))[[1]]
  if (length(match) == 2L) match[2] else NULL
}

#* Requires the service token on every path except /healthz
#*
#* A route added later is protected unless it is named here. Without a configured token
#* nothing is served (503); a missing, malformed or wrong credential is answered the same
#* way (401), so a caller cannot tell them apart.
#*
#* @filter service_token
function(req, res) {
  if (identical(req$PATH_INFO, "/healthz")) {
    return(plumber::forward())
  }

  if (!nzchar(service_token)) {
    res$status <- 503
    res$setHeader("Content-Type", "application/json")
    res$body <- '{"error":"service token not configured"}'
    return(res)
  }

  presented <- bearer_token(req$HTTP_AUTHORIZATION)
  if (is.null(presented) || !service_token_matches(presented)) {
    res$status <- 401
    res$setHeader("WWW-Authenticate", "Bearer")
    res$body <- ""
    return(res)
  }

  plumber::forward()
}

normalize_parent_id <- function(value) {
  normalized <- trimws(as.character(value))
  normalized[normalized %in% c("", "0", "NA", "N/A", "null", "NULL")] <- NA_character_
  normalized
}

normalize_text <- function(value) {
  normalized <- as.character(value)
  normalized[is.na(normalized)] <- ""
  gsub("[\t\r\n]+", " ", normalized)
}

# Drawing sizes. The callers scale the drawing to fit a card or a page, so what makes it legible
# is how large the text is relative to the canvas, not its point size. The canvas is therefore
# sized to the family (canvas_size): the text and the symbols keep one size, and a family with
# few people gets a small canvas rather than a large one that is mostly empty.
label_cex <- 1          # labels, in multiples of the device's 12 pt
symbol_size <- 1.2      # symbols, relative to the label text (Pedixplorer's symbolsize)
legend_cex <- 0.9       # the legend lines under the drawing

# The narrowest canvas, in inches. It caps how large a family of a few people is drawn: shown
# 11 inches wide (a landscape page), the 12 pt labels come out at 12 pt at most.
min_canvas_width <- 11

# Labels are wrapped so that a person takes little width: the width of the widest label sets the
# distance between two people, and with it how far the drawing is scaled down to fit. How tightly
# is decided per drawing (fit_drawing) from these line lengths, in characters; the first is
# preferred when two serve equally well.
label_wrap_widths <- c(18L, 26L, 12L, 40L)

wrap_words <- function(text, width) {
  vapply(text, function(x) {
    if (is.na(x) || !nzchar(trimws(x))) return("")
    # "(Age 58)" stays on one line: its space is a no-break space while the text is wrapped
    kept <- gsub("\\((\\S+) (\\S+)\\)", "(\\1\u00a0\\2)", x, perl = TRUE)
    # strwrap breaks before a line reaches `width` characters
    lines <- strwrap(kept, width = width + 1L)
    gsub("\u00a0", " ", paste(lines, collapse = "\n"), fixed = TRUE)
  }, FUN.VALUE = character(1), USE.NAMES = FALSE)
}

# The cancer label is a list of "; "-separated diagnoses. Diagnoses share a line while they fit;
# one that is too long for a line by itself is wrapped between its words.
wrap_cancer_label <- function(text, width) {
  vapply(text, function(x) {
    if (is.na(x) || !nzchar(trimws(x))) return("")
    entries <- trimws(strsplit(x, ";")[[1]])
    entries <- entries[nzchar(entries)]
    lines <- character(0)
    current <- ""
    for (entry in entries) {
      candidate <- if (nzchar(current)) paste(current, entry, sep = "; ") else entry
      if (nzchar(current) && nchar(candidate) > width) {
        lines <- c(lines, current)
        current <- entry
      } else {
        current <- candidate
      }
    }
    if (nzchar(current)) lines <- c(lines, current)
    paste(wrap_words(lines, width), collapse = "\n")
  }, FUN.VALUE = character(1), USE.NAMES = FALSE)
}

# One label under each symbol: the name and age, then the diagnoses, each wrapped
plot_labels <- function(pedigree_df, width) {
  name_lines <- wrap_words(pedigree_df$display_id, width)
  cancer_lines <- wrap_cancer_label(pedigree_df$cancer_label, width)
  ifelse(nzchar(cancer_lines), paste(name_lines, cancer_lines, sep = "\n"), name_lines)
}

# What the labels and a symbol measure in inches on the open device
measure_drawing <- function(labels) {
  labels <- labels[nzchar(labels)]
  if (length(labels) == 0L) labels <- "1g"
  list(
    label_width = max(strwidth(labels, units = "inches", cex = label_cex)),
    label_height = max(strheight(labels, units = "inches", cex = label_cex)),
    line_height = strheight("1g", units = "inches", cex = label_cex),
    # Pedixplorer's own symbol size (set_plot_area), when nothing else limits it
    box = symbol_size * strwidth("ABC", units = "inches", cex = label_cex) * 2.5 / 3,
    margin_line = par("csi")
  )
}

# The canvas for a family laid out over `generations` rows and `span` positions (the distance
# between the leftmost and the rightmost person): each person gets the width of the widest label,
# each generation the height of its symbol, the tallest label and the lines to the next one.
canvas_size <- function(measure, span, generations) {
  slot <- max(measure$label_width + 0.2, 2.2 * measure$box)
  plot_width <- span * slot + measure$box
  width <- max(min_canvas_width, plot_width + slot)
  side <- (width - plot_width) / 2

  # A label ends above the line that joins the next generation's siblings, which Pedixplorer
  # draws a quarter of the way up from them
  below_symbol <- 1.4 * measure$box + measure$line_height + measure$label_height
  generation_height <- below_symbol / 0.7
  plot_height <- (generations - 1) * generation_height +
    measure$box + measure$label_height + 2 * measure$line_height

  # Room above for the proband's ring, below for the two legend lines
  top <- 0.3
  bottom <- 4.5 * measure$margin_line
  list(
    width = width,
    height = plot_height + top + bottom,
    mai = c(bottom, side, top, side)
  )
}

normalize_flag <- function(value, default = FALSE) {
  normalized <- tolower(trimws(as.character(value)))
  result <- rep(default, length(normalized))
  result[normalized %in% c("1", "true", "t", "yes", "y")] <- TRUE
  result[normalized %in% c("0", "false", "f", "no", "n")] <- FALSE
  result[normalized %in% c("", "na", "n/a", "null")] <- default
  result
}

# The labels and the canvas for a family: of the wrappings in label_wrap_widths, the one that
# leaves the text largest once the drawing is fitted to a landscape page, which is how the
# report's PDF shows it. Short lines suit a wide generation, long ones a person with many
# diagnoses, whose label would otherwise make every generation tall. Text measures the same
# whatever the size of the canvas, so it is measured on a scratch device before the real one
# is opened.
fit_drawing <- function(pedigree_df, span, generations) {
  scratch <- tempfile(fileext = ".svg")
  svg(filename = scratch, width = 7, height = 7)
  dev_id <- dev.cur()
  on.exit({
    if (dev_id %in% dev.list()) dev.off(dev_id)
    unlink(scratch)
  }, add = TRUE)
  plot.new()

  best <- NULL
  for (width in label_wrap_widths) {
    labels <- plot_labels(pedigree_df, width)
    canvas <- canvas_size(measure_drawing(labels), span, generations)
    text_scale <- round(min(11 / canvas$width, 8.5 / canvas$height), 2)
    if (is.null(best) || text_scale > best$text_scale) {
      best <- list(labels = labels, canvas = canvas, text_scale = text_scale)
    }
  }
  best
}

# Pedixplorer joins a couple to its children with a slanted line whenever the children are not
# right below it, and the slant runs through the labels under the couple's generation. Each such
# line (one segment per family with branch = 0) becomes a drop from the couple to the level of
# the line that joins the siblings, below the labels, and a run along that level.
square_parent_lines <- function(df) {
  slanted <- df$id == "line_parent_mid"
  if (!any(slanted)) {
    return(df)
  }
  # A row runs from the sibling line (x0, y0) up to the couple (x1, y1)
  drop <- df[slanted, , drop = FALSE]
  drop$x0 <- drop$x1
  run <- df[slanted, , drop = FALSE]
  run$y1 <- run$y0
  rbind(df[!slanted, , drop = FALSE], drop, run[run$x0 != run$x1, , drop = FALSE])
}

# Draws a green ring around the proband's symbol, sized from the symbol itself. It is drawn on
# the open plot, in the plot's coordinates (plot_data$par_usr).
draw_proband_ring <- function(plot_data, pedigree_df) {
  proband_rows <- pedigree_df[pedigree_df$proband, , drop = FALSE]
  if (nrow(proband_rows) == 0) {
    return(invisible(NULL))
  }
  proband_row <- proband_rows[1, , drop = FALSE]

  # The proband's label row gives the position: its text is drawn a fixed distance below the
  # top of the symbol (ped_to_plotdf, id_pos 1.4 and label_dist[1])
  label_rows <- plot_data$df[
    plot_data$df$id == "id" & !is.na(plot_data$df$label) & plot_data$df$label == proband_row$plot_label,
    ,
    drop = FALSE
  ]
  if (nrow(label_rows) == 0) {
    return(invisible(NULL))
  }

  boxw <- plot_data$par_usr$boxw
  boxh <- plot_data$par_usr$boxh
  x <- label_rows$x0[1]
  y <- label_rows$y0[1] - (1.4 * boxh + plot_data$par_usr$labh) + boxh / 2

  grow <- 1.4
  rx <- grow * boxw / 2
  ry <- grow * boxh / 2
  if (proband_row$sex == 1L) {
    ring_x <- x + rx * c(-1, 1, 1, -1)
    ring_y <- y + ry * c(-1, -1, 1, 1)
  } else if (proband_row$sex == 2L) {
    angle <- seq(0, 2 * pi, length.out = 73)
    ring_x <- x + rx * cos(angle)
    ring_y <- y + ry * sin(angle)
  } else {
    ring_x <- x + 1.2 * rx * c(0, 1, 0, -1)
    ring_y <- y + 1.2 * ry * c(-1, 0, 1, 0)
  }

  op <- par(usr = plot_data$par_usr$usr, xpd = NA)
  on.exit(par(op), add = TRUE)
  polygon(ring_x, ring_y, border = "#33a33b", col = NA, lwd = 2.5)
  invisible(NULL)
}

build_pedixplorer_df <- function(data_df) {
  names(data_df) <- tolower(names(data_df))
  # Columns are read with [[ ]], which matches a column name exactly ($ would also accept a prefix)

  has_legacy_quadrants <- all(c("ul", "ur", "ll", "lr") %in% names(data_df))

  famid <- if ("famid" %in% names(data_df)) {
    normalize_text(data_df[["famid"]])
  } else if ("ped" %in% names(data_df)) {
    normalize_text(data_df[["ped"]])
  } else {
    rep("1", nrow(data_df))
  }

  id <- normalize_text(data_df[["id"]])
  dadid <- if ("dadid" %in% names(data_df)) normalize_parent_id(data_df[["dadid"]]) else rep(NA_character_, nrow(data_df))
  momid <- if ("momid" %in% names(data_df)) normalize_parent_id(data_df[["momid"]]) else rep(NA_character_, nrow(data_df))
  sex <- suppressWarnings(as.integer(data_df[["sex"]]))
  sex[is.na(sex)] <- 3L

  # The legacy layout (ped1.txt, the README's sample) has no proband column. FHHS numbers the
  # proband 7 in every file it sends (FamilyMember.PROBAND_ID), so that is the fallback.
  proband <- if ("proband" %in% names(data_df)) {
    normalize_flag(data_df[["proband"]])
  } else {
    id == "7"
  }

  affection <- if ("affection" %in% names(data_df)) {
    normalize_flag(data_df[["affection"]])
  } else if (has_legacy_quadrants) {
    rowSums(data_df[, c("ul", "ur", "ll", "lr")], na.rm = TRUE) > 0
  } else {
    rep(FALSE, nrow(data_df))
  }

  deceased <- if ("deceased" %in% names(data_df)) {
    normalize_flag(data_df[["deceased"]])
  } else if ("status" %in% names(data_df)) {
    trimws(as.character(data_df[["status"]])) %in% c("1", "deceased", "DECEASED")
  } else {
    rep(FALSE, nrow(data_df))
  }

  display_id <- if ("display_id" %in% names(data_df)) {
    normalize_text(data_df[["display_id"]])
  } else if ("label" %in% names(data_df)) {
    normalize_text(gsub("_", " ", data_df[["label"]]))
  } else {
    id
  }

  cancer_label <- if ("cancer_label" %in% names(data_df)) {
    normalize_text(data_df[["cancer_label"]])
  } else {
    rep("", nrow(data_df))
  }

  data.frame(
    famid = famid,
    id = id,
    dadid = dadid,
    momid = momid,
    sex = sex,
    deceased = deceased,
    proband = proband,
    affection = affection,
    avail = FALSE,
    display_id = display_id,
    cancer_label = cancer_label,
    stringsAsFactors = FALSE
  )
}

#* Generates an SVG image from a pedigree data frame
#*
#* This endpoint accepts a tab-delimited file containing pedigree data and
#* generates an SVG visualization of the family tree. The canvas is sized to the family
#* (canvas_size), so the labels and symbols stay legible when the image is scaled to fit.
#* The SVG is returned as a character string.
#*
#* @post /svg
#* @param ped:file A tab-delimited file containing pedigree data
#* @serializer contentType list(type="image/svg+xml")
function(ped, res) {
  # Requests are handled one at a time, so a device still open here was left by an earlier one
  graphics.off()

  # plumber hands a text/plain part over as text and any other part (application/octet-stream,
  # what curl sends for a file without a known extension) as raw bytes
  file_content <- ped[[1]]
  if (is.raw(file_content)) file_content <- rawToChar(file_content)

  data_df <- read.table(
    text = file_content,
    header = TRUE,
    sep = "\t",
    na.strings = "NA",
    stringsAsFactors = FALSE,
    quote = "",
    comment.char = ""
  )

  # Laying out a pedigree takes time that grows with its size, and requests are served one at
  # a time, so a pedigree over the limit is refused before any layout work (413, as for a body
  # over the size limit).
  if (nrow(data_df) > max_pedigree_rows) {
    res$status <- 413
    res$setHeader("Content-Type", "application/json")
    res$body <- sprintf('{"error":"a pedigree may have at most %d people"}', max_pedigree_rows)
    return(res)
  }

  pedigree_df <- build_pedixplorer_df(data_df)

  as_pedigree <- function(df) {
    suppressWarnings(
      Pedigree(
        df,
        col_aff = "affection",
        col_avail = "avail",
        colors_aff = c("white", "red"),
        colors_unaff = c("white", "white"),
        colors_avail = c("black", "black")
      )
    )
  }

  # The layout says how many generations there are and how far apart the outermost people
  # are; with what the labels measure, that gives the labels' wrapping and the canvas.
  layout <- suppressWarnings(align(as_pedigree(pedigree_df)))
  span <- diff(range(layout$pos[layout$nid > 0]))
  generations <- nrow(layout$pos)
  fit <- fit_drawing(pedigree_df, span, generations)
  canvas <- fit$canvas
  pedigree_df$plot_label <- fit$labels
  pedigree_obj <- as_pedigree(pedigree_df)

  # Create a temporary file for the SVG
  svg_file <- tempfile(fileext = ".svg")
  svg(filename = svg_file, width = canvas$width, height = canvas$height)
  # Close this request's device and remove its file however the function exits
  dev_id <- dev.cur()
  on.exit({
    if (dev_id %in% dev.list()) dev.off(dev_id)
    unlink(svg_file)
  }, add = TRUE)
  par(mai = canvas$mai)

  plot_data <- suppressWarnings(
    ped_to_plotdf(
      pedigree_obj,
      aff_mark = FALSE,
      id_lab = "plot_label",
      symbolsize = symbol_size,
      cex = label_cex,
      branch = 0
    )
  )

  plot_data$df <- subset(plot_data$df, !(id %in% c("consultand-proband", "proband")))
  plot_data$df <- square_parent_lines(plot_data$df)

  suppressWarnings(
    plot_fromdf(
      plot_data$df,
      usr = plot_data$par_usr$usr,
      boxw = plot_data$par_usr$boxw,
      boxh = plot_data$par_usr$boxh
    )
  )
  draw_proband_ring(plot_data, pedigree_df)

  mtext("Red fill = Family member with cancer", side = 1, line = 1.5, cex = legend_cex, col = "red")

  if (grepl("*", file_content, fixed = TRUE)) {
    mtext("* Indicates multiple diagnoses of the same cancer type.", side = 1, line = 2.8, cex = legend_cex, col = "black")
  }

  dev.off(dev_id)

  # Read SVG content and return
  svg_content <- paste(readLines(svg_file, warn = FALSE), collapse = "\n")
  return(svg_content)
}

#* Health check endpoint
#*
#* Returns a simple status object, with the image's version, to verify the API is running and
#* responsive.
#*
#* @get /healthz
function() {
  list(status = "ok", version = pedigree_version)
}