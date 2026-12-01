#!/usr/bin/env Rscript

suppressPackageStartupMessages(library(data.table))
source("opening_experience.R")

applications <- as.data.table(readRDS("../etl/transformed/small_applications.rds"))
hires <- applications[status == "filled" & hr_charge_rate > 0.25 &
                      prior_earnings > 0.25 & prior_hours > 0.25]
saveRDS(opening_experience(hires, "Hired worker"), "../computed_objects/compare_experience_hired.rds")
