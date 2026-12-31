# ElicitSurvey FHHS Pedigree API - third-party notices
#
# Writes Notice.txt: every R package the image holds, direct or transitive, with its version,
# the license it declares and where it came from (Pedigree#31). The Dockerfile runs it once the
# packages are installed, so the file in the image is a list of what that image contains. The
# repository's Notice.txt is a copy of it, and ci/smoke.sh fails when the two differ.
#
# The output holds no date and no path that changes between builds, and is sorted without
# regard to the locale, so two builds of one commit write the same file.
#
# Usage: Rscript notices.R <output file>

output <- commandArgs(trailingOnly = TRUE)
if (length(output) != 1L) {
  stop("usage: Rscript notices.R <output file>", call. = FALSE)
}

installed <- installed.packages(fields = c("License", "Priority", "biocViews"))
installed <- installed[order(tolower(installed[, "Package"]), installed[, "Package"], method = "radix"), , drop = FALSE]

# Where a package came from: R itself (base and recommended packages), Bioconductor (only its
# packages declare biocViews) or CRAN, which is all the Dockerfile installs from otherwise.
origin <- ifelse(
  !is.na(installed[, "Priority"]), "R",
  ifelse(!is.na(installed[, "biocViews"]), "Bioconductor", "CRAN")
)

license <- gsub("[[:space:]]+", " ", trimws(installed[, "License"]))
license[is.na(license) | !nzchar(license)] <- "not declared"
if (any(license == "not declared")) {
  stop(
    "no license declared by: ",
    paste(installed[license == "not declared", "Package"], collapse = ", "),
    call. = FALSE
  )
}

r_version <- paste(R.version$major, R.version$minor, sep = ".")
library_paths <- sort(unique(installed[, "LibPath"]), method = "radix")
columns <- cbind(
  Package = installed[, "Package"],
  Version = installed[, "Version"],
  Source = origin,
  License = license
)
table_rows <- rbind(colnames(columns), columns)
widths <- apply(table_rows, 2L, function(column) max(nchar(column)))
format_row <- function(row) {
  trimws(paste(sprintf("%-*s", widths, row), collapse = "  "), which = "right")
}

lines <- c(
  "ElicitSurvey Pedigree: third-party notices",
  "",
  sprintf("This image runs R %s (GPL-2 | GPL-3, https://www.r-project.org/) and the %d R packages", r_version, nrow(installed)),
  "listed below: the ones the service loads (plumber, sodium, Pedixplorer), the ones those",
  "depend on, and the packages that are part of R. Each line gives the license the package",
  "declares in its DESCRIPTION file.",
  "",
  "Where a license reads \"file LICENSE\" (or LICENCE), that file names the copyright holders and",
  "is in the image in the package's own directory, under",
  paste0("  ", library_paths, "/<package>/"),
  sprintf("The texts of the common licenses are in %s/.", file.path(R.home("share"), "licenses")),
  "",
  "Source: CRAN (https://cran.r-project.org/), Bioconductor (https://bioconductor.org/) or R,",
  "for a package that is part of the R distribution.",
  "",
  "Written by notices.R when the image is built; do not edit it by hand.",
  "",
  format_row(colnames(columns)),
  format_row(strrep("-", widths)),
  apply(columns, 1L, format_row)
)

writeLines(lines, output, useBytes = TRUE)
