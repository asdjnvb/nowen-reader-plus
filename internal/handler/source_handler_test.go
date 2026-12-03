package handler

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/model"
)

func TestSourceRoutesListAndManageInstances(t *testing.T) {
	t.Setenv("DATA_DIR", t.TempDir())
	gin.SetMode(gin.TestMode)

	router := gin.New()
	router.Use(func(c *gin.Context) {
		c.Set(middleware.ContextKeyUser, &model.AuthUser{ID: "test-admin", Username: "admin", Role: "admin"})
		c.Next()
	})
	registerSourceRoutes(router.Group("/api"))

	recorder := httptest.NewRecorder()
	router.ServeHTTP(recorder, httptest.NewRequest(http.MethodGet, "/api/sources", nil))
	if recorder.Code != http.StatusOK {
		t.Fatalf("list sources failed: %d %s", recorder.Code, recorder.Body.String())
	}
	var list struct {
		Providers []struct{ ID string } `json:"providers"`
		Instances []interface{}         `json:"instances"`
	}
	if err := json.Unmarshal(recorder.Body.Bytes(), &list); err != nil {
		t.Fatalf("decode list: %v", err)
	}
	ids := map[string]bool{}
	for _, provider := range list.Providers {
		ids[provider.ID] = true
	}
	if !ids["legado"] {
		t.Fatalf("built-in provider missing: %+v", ids)
	}

	legadoJSON := `{"bookSourceName":"测试源","bookSourceUrl":"https://example.com","bookSourceType":0,"enabled":true}`
	body := `{"provider":"legado","name":"测试源","baseUrl":"https://example.com","enabled":true,"options":{"legadoJson":` + strconv.Quote(legadoJSON) + `}}`
	recorder = httptest.NewRecorder()
	request := httptest.NewRequest(http.MethodPost, "/api/sources/instances", strings.NewReader(body))
	request.Header.Set("Content-Type", "application/json")
	router.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusOK {
		t.Fatalf("create instance failed: %d %s", recorder.Code, recorder.Body.String())
	}
	var created struct {
		Instance struct{ ID string } `json:"instance"`
	}
	if err := json.Unmarshal(recorder.Body.Bytes(), &created); err != nil || created.Instance.ID == "" {
		t.Fatalf("decode created instance: %v %s", err, recorder.Body.String())
	}

	recorder = httptest.NewRecorder()
	router.ServeHTTP(recorder, httptest.NewRequest(http.MethodGet, "/api/sources/instances", nil))
	if recorder.Code != http.StatusOK || !strings.Contains(recorder.Body.String(), created.Instance.ID) {
		t.Fatalf("list instances failed: %d %s", recorder.Code, recorder.Body.String())
	}

	recorder = httptest.NewRecorder()
	router.ServeHTTP(recorder, httptest.NewRequest(http.MethodDelete, "/api/sources/instances/"+created.Instance.ID, nil))
	if recorder.Code != http.StatusOK {
		t.Fatalf("delete instance failed: %d %s", recorder.Code, recorder.Body.String())
	}
}
