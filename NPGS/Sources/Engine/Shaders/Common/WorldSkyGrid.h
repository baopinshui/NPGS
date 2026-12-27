#ifndef NPGS_WORLD_SKY_GRID
#define NPGS_WORLD_SKY_GRID
// Each partition has one subtree per occupied direction cell.
// The overflow-root block is padded to four words for the following source records.
#define NPGS_SKY_FINE_CELLS (6u * 128u * 128u)
#define NPGS_SKY_COARSE_CELLS (6u * 32u * 32u)
#define NPGS_SKY_OVERFLOW_ROOTS (2u * NPGS_SKY_FINE_CELLS)
#define NPGS_SKY_OVERFLOW_CELLS (NPGS_SKY_OVERFLOW_ROOTS + 4u)
#define NPGS_SKY_INDEXED_CELLS (NPGS_SKY_OVERFLOW_CELLS + 2u * NPGS_SKY_COARSE_CELLS)
#define NPGS_SKY_GRID_WORDS (NPGS_SKY_INDEXED_CELLS + 2u * NPGS_SKY_COARSE_CELLS)
#endif
