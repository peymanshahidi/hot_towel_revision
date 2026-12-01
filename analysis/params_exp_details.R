#!/usr/bin/env Rscript

suppressPackageStartupMessages(
    library(HotTowelR)
)

addParam <- JJHmisc::genParamAdder("../writeup/params_exp_details.tex")



df.openings.all <- readRDS("../etl/transformed/openings.rds") %>%
    filter((test_cell_id %in% 399:405)
           & !bad
           & visibility != "private"
           & num_applications > 0)

disclosure <- filter(df.openings.all, G2 | G3 | G4 | G5 | G6)
df.openings <- filter(disclosure, is.first.opening)

allocations <- df.openings %>%
    with(., table(ambigious.arm, contractor.shown)/nrow(.)) %>% multiply_by(100) %>% round(1)

addParam("\\AmbigShown", allocations[[2, 2]])
addParam("\\AmbigNotShown", allocations[[2, 1]])
addParam("\\ExpShown", allocations[[1, 2]])
addParam("\\ExpNotShown", allocations[[1, 1]])

allocations <- df.openings %>%
    with(., table(ambigious.arm, contractor.shown)) 

addParam("\\AmbigShownN", allocations[[2, 2]] %>% formatC(big.mark = ","))
addParam("\\AmbigNotShownN", allocations[[2, 1]] %>% formatC(big.mark = ","))
addParam("\\ExpShownN", allocations[[1, 2]] %>% formatC(big.mark = ","))
addParam("\\ExpNotShownN", allocations[[1, 1]] %>% formatC(big.mark = ","))


date.end <- df.openings %$% allocated_ts %>% as.Date  %>% max %>% as.character
addParam("\\expEnd", date.end)

date.start <- df.openings %$% allocated_ts %>% as.Date  %>% min %>% as.character
addParam("\\expStart", date.start)


df.openings %>% nrow %>% formatC(big.mark = ",") %>% addParam("\\totalOpeningCount", .)

disclosure %>% nrow %>% formatC(big.mark = ",") %>% addParam("\\totalOpeningCountMultiple", .)


addParam("\\TotalFilledSampleSize", formatC(sum(df.openings.all$num_hires > 0), big.mark = ","))
