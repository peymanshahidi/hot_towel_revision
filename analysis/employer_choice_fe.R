#!/usr/bin/env Rscript

suppressPackageStartupMessages(
    library(HotTowelR)
)

df.openings <- readRDS("../etl/transformed/openings.rds") %>%
    group_by(employer) %>% 
    mutate(openings.per.employer = length(employer))

MAX.OPENINGS.PER.EMPLOYER <- 10


m.ht <- felm(HT ~ opening.rank |employer|0|employer,
             data = subset(df.openings,
                           openings.per.employer < MAX.OPENINGS.PER.EMPLOYER))

m.mt <- felm(MT ~ opening.rank | employer|0|employer,
             data = subset(df.openings,
              openings.per.employer < MAX.OPENINGS.PER.EMPLOYER))

m.lt <- felm(LT ~ opening.rank | employer|0|employer,
             data = subset(df.openings,
              openings.per.employer < MAX.OPENINGS.PER.EMPLOYER))

m.ht.inter <- felm(HT ~ opening.rank*as.numeric(G2) | employer|0|employer,
                   data = subset(df.openings,
                       openings.per.employer < MAX.OPENINGS.PER.EMPLOYER))

out.file <- "../writeup/tables/employer_choice_fe.tex"
sink(file = "/dev/null")
s <- stargazer(m.lt, m.mt, m.ht, m.ht.inter,  
               title = paste("Tier choice across successive postings by the same employer"),
               no.space = TRUE,
               font.size = "small", 
               label = "tab:employer_choice_fe",
               omit.stat = c("aic", "f", "adj.rsq", "ll", "bic", "ser"),
               dep.var.labels = c("\\textsc{LowTier}",
                                  "\\textsc{MedTier}",
                                  "\\textsc{HighTier}",  "\\textsc{HighTier}"),
               covariate.labels = c("\\textsc{OpeningRank}", "Explicit shown cell",
                                    "Explicit shown cell x \\textsc{OpeningRank}")
               )
sink()
note <- paste("Each outcome indicates the tier selected for the opening. The sample includes all experimental cells and employers with one to nine openings in the analysis file. \\textsc{OpeningRank} is the recorded position in the employer's posting sequence, which can exceed the number of openings retained in this file. Each regression includes employer fixed effects. Only repeat posters contribute to the within-employer slope. In column (4), the explicit shown cell is cell 401 and the comparison group comprises all other cells. Standard errors are clustered by employer. \\starlanguage")
AddTableNote(s, out.file, note = NoteWrapper(note, 1))
