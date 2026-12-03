package handler

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// UpdateMetadata lets a library manager edit all series-level metadata fields by hand.
// Manual edits lock the series structure by default so the next scan cannot
// silently overwrite what the user just typed.
func (h *SeriesHandler) UpdateMetadata(c *gin.Context) {
	detail, err := store.GetSeriesDetail(c.Param("id"), getUserID(c))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to load comic series"})
		return
	}
	if detail == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Comic series not found"})
		return
	}
	canManage, _ := store.UserCanManageLibrary(getUserID(c), detail.Series.LibraryID)
	if !canManage {
		c.JSON(http.StatusForbidden, gin.H{"error": "No permission to manage this series"})
		return
	}

	var body struct {
		Title                *string  `json:"title"`
		CoverURL             *string  `json:"coverUrl"`
		Author               *string  `json:"author"`
		Description          *string  `json:"description"`
		Year                 *int     `json:"year"`
		Publisher            *string  `json:"publisher"`
		Language             *string  `json:"language"`
		Genre                *string  `json:"genre"`
		Status               *string  `json:"status"`
		ExternalRating       *float64 `json:"externalRating"`
		ExternalRatingMax    *float64 `json:"externalRatingMax"`
		ExternalRatingSource *string  `json:"externalRatingSource"`
		MetadataLocked       *bool    `json:"metadataLocked"`
		ManualLocked         *bool    `json:"manualLocked"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}

	trim := func(value *string, maxLen int) *string {
		if value == nil {
			return nil
		}
		clean := strings.TrimSpace(*value)
		if len(clean) > maxLen {
			clean = clean[:maxLen]
		}
		return &clean
	}

	update := store.SeriesMetadataUpdate{
		Title:                trim(body.Title, 300),
		CoverURL:             trim(body.CoverURL, 2048),
		Author:               trim(body.Author, 500),
		Description:          trim(body.Description, 20000),
		Year:                 body.Year,
		Publisher:            trim(body.Publisher, 300),
		Language:             trim(body.Language, 100),
		Genre:                trim(body.Genre, 1000),
		Status:               trim(body.Status, 100),
		ExternalRating:       body.ExternalRating,
		ExternalRatingMax:    body.ExternalRatingMax,
		ExternalRatingSource: trim(body.ExternalRatingSource, 100),
		MetadataLocked:       body.MetadataLocked,
	}
	manualLocked := true
	if body.ManualLocked != nil {
		manualLocked = *body.ManualLocked
	}
	update.ManualLocked = &manualLocked

	if err := store.UpdateSeriesMetadata(c.Param("id"), update); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update series metadata"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}
