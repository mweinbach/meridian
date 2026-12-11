#ifndef MERIDIAN_C_OCEAN_H
#define MERIDIAN_C_OCEAN_H

#include <stdint.h>
#include <stddef.h>

// SI units. X and Z start at the lower horizontal corner, Y at mean
// water level. Each axis has a one-cell halo. X is contiguous, then Z, Y.
typedef struct { float x, y, z; } MOVector;
typedef struct {
    int32_t nx, ny, nz, layers, iterations, sponge;
    float dx, gravity, density, airDensity, viscosity, tension;
    float windX, windZ;
} MOGrid;

// The scalar fields live at cell centres. Velocity components live on
// the three positive faces. Pressure stores gauge pressure divided by rho.
// Water and open capacity are fractions of a complete cubic cell.
typedef struct {
    MOVector v;
    float water, pressure, foam, capacity;
} MOCell;

typedef struct { float capacity; int32_t owner; } MOBed;
typedef struct { float friction, roughness, porosity; } MOMaterial;
typedef struct { float kx, kz, phase, omega, amplitude, harmonic; } MOWave;
typedef struct { float radius, height; } MORing;

typedef struct {
    MOVector center, axisX, axisY, axisZ, half;
    MOVector linear, angular, inverseMoments;
    float inverseMass, ballast, drag, volumeScale, displacement;
    int32_t owner, parent, sphere, ringStart, ringCount;
} MOHull;

typedef struct {
    MOVector impulse, torque;
    MOVector wetMoment, flowMoment;
    float displacedVolume, wettedArea, surface, hydrostaticImpulse;
} MOReaction;

typedef struct {
    MOVector moment, direction, momentum;
    double energy, impulse, volume, depthMoment;
} MOImpact;

typedef struct {
    float elevation, bottom, highest, foam;
    MOVector velocity;
    float breaking, vorticity, convergence;
    int32_t layers;
} MOColumn;

typedef struct {
    double waterBefore, waterAfter, boundaryVolume, roundoffVolume;
    double kineticEnergy, windWork, wallLoss, turbulentLoss, fluidArea;
    MOVector momentum;
    float peakSpeed, peakCourant, rmsDivergence, maxDivergence;
    int32_t substeps, wetCells, surfaceCells, isolatedCells, constrainedSteps;
} MOStatistics;

typedef struct MOScratch MOScratch;
MOScratch *mo_create(MOGrid grid);
void mo_destroy(MOScratch *scratch);
size_t mo_count(MOGrid grid);
void mo_initialize(MOScratch *scratch, MOGrid grid, MOCell *state, const MOBed *bed,
                   const MOWave *waves, int waveCount, const MOHull *bodies, int bodyCount,
                   const MORing *rings, int atRest);
void mo_advance(MOScratch *scratch, MOGrid grid, MOCell *state, const MOBed *bed,
                const MOWave *waves, int waveCount, const MOHull *bodies, int bodyCount,
                const MORing *rings, const MOMaterial *materials, int materialCount,
                MOReaction *reactions, MOImpact *impacts, float dt, MOStatistics *stats);
void mo_columns(MOGrid grid, const MOCell *state, const MOBed *bed, MOColumn *columns);
void mo_moments(MOGrid grid, const MOCell *state, MOStatistics *stats);

typedef struct { MOVector position, normal; float foam, crest; } MOSurfacePoint;
typedef struct {
    MOSurfacePoint *vertices;
    uint32_t *indices, *border;
    int32_t vertexCount, indexCount, borderCount;
} MOSurface;
MOSurface mo_surface(MOGrid grid, const MOCell *state, const MOColumn *columns);
void mo_free_surface(MOSurface surface);
#endif
