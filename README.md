# Where do devices wait? Receiving-flow analysis for a refurbished-electronics warehouse

**Tools:** SQL (SQLite: CTEs, window functions, conditional aggregation), Python (data generation, matplotlib)
**Data:** synthetic. A fictional company ("Brightline Refurb"), 61 days, 269 purchase orders from 5 vendors,
24,777 devices and 119,000 stage scans. No real company, person or record. The data is made realistically messy on
purpose, so cleaning it is part of the work.

## The question
Operations leadership says: "Devices sit too long before they can be sold, and the vendor counts are a headache.
Where is the time going, and what should we fix first?"

## Data cleaning (before trusting any number)
| Issue found | Rows | How it was handled |
|---|---|---|
| Scans logged twice (same device, stage and time) | 1,756 | collapsed to one scan per device per stage |
| Scans with no timestamp | 232 | excluded from timing |
| Devices with no serial | 448 | kept; flagged by vendor |
| Serials used by more than one device | 90 | flagged as data errors |
| 23 spellings of 7 models ("Lat 5430", "LATITUDE-5430"...) | — | normalised to 7 canonical names |

The cleaning lives in two SQL views (`events_clean`, `devices_clean`) so every later query uses the same rules.

## Findings

### 1. Grading is the bottleneck: devices wait 5 days for it
| Step | Median wait | 90th percentile |
|---|---|---|
| received -> scanned | 0.9 hours | 1.6 hours |
| **scanned -> graded** | **120 hours (5 days)** | **239 hours (10 days)** |
| graded -> stocked | 3.4 hours | 11.3 hours |

Receiving and scanning are fast. Scanning averages **562 devices a working day**; grading averages **490**. That gap
of about 70 a day built a backlog from ~300 devices on Sep 1 to **over 3,000 by mid-October** (peak 4,185 on Oct 20).
On Oct 31, 1,667 devices had been waiting more than 5 days and 423 more than 10.

![daily flow](results/1_daily_flow.png)

### 2. Mondays bring almost twice Friday's volume
| | Mon | Tue | Wed | Thu | Fri |
|---|---|---|---|---|---|
| devices per day | 771 | 536 | 634 | 497 | 402 |

Weekend deliveries land on Monday. The scanners absorb it, but each Monday adds a spike to the grading queue that the
rest of the week can't clear.

### 3. One vendor causes most of the count and data problems
| Vendor | POs with wrong count | Devices with no serial | Duplicate serials | Misspelled models |
|---|---|---|---|---|
| **Delta Lease Returns** | **31.6%** | **5.2%** | **1.6%** | **24.4%** |
| Others (range) | 7.9%-23.3% | 0.8%-1.1% | 0.4%-0.6% | 5.8%-6.3% |

Delta accounts for 22% of devices but 40% of the purchase orders with a wrong count (18 of 45), and nearly five
times the missing-serial rate of any other vendor.

![vendor discrepancy](results/2_vendor_discrepancy.png)

### 4. New scanners reach full output in about two weeks
Two scanners started Sep 26. Measured against experienced scanners in the same week (which removes the effect of
weekly volume): 77% in week 1, 89% in week 2, then at or above 100% from week 3.

![new hire ramp](results/3_new_hire_ramp.png)

## Recommendations
1. **Add grading capacity of about 15%** (roughly 70-80 devices a day): cross-train one scanner to grade Tue-Fri,
   when scanning volume is lowest. This stops the backlog growing. Clearing the 3,000 already waiting needs capacity on
   top of that (temporary overtime, or a second cross-trained person until the queue is under one day's work).
2. **Smooth Mondays:** ask the highest-volume vendors to deliver Tuesday-Thursday, or hold part of Monday's arrivals
   for Friday.
3. **Raise Delta Lease Returns with purchasing:** require a manifest with serials before shipping, and track their
   mismatch rate monthly. Their data errors also slow grading and listing.
4. **Plan hiring two weeks ahead of need:** new scanners run at 75-90% for their first two weeks.

## What I'd do next with real data
Grading time by device category (phones vs laptops), whether the backlog delays revenue (days to sale), and a
weekly dashboard of backlog age so the queue is seen before it reaches 3,000.

## How to run
```
python3 generate.py   # makes data/receiving.db (and raw CSVs)
python3 run.py        # runs analysis.sql, writes results/results.md and the charts
```
Every query, with its result, is in [results/results.md](results/results.md).
