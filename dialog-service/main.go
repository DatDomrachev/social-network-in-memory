package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"time"
	"strconv"
	"github.com/gin-gonic/gin"
)

type DialogMessage struct {
	From      string    `json:"from"`
	To        string    `json:"to"`
	Text      string    `json:"text"`
	Timestamp time.Time `json:"timestamp"`
}

type MessageSendRequest struct {
	Text string `json:"text" binding:"required"`
}

type DialogPreview struct {
	Peer          string    `json:"peer"`
	LastText      string    `json:"last_text"`
	LastTimestamp time.Time `json:"last_timestamp"`
}

type DialogStorage interface {
	Init(ctx context.Context) error
	Send(ctx context.Context, from, to, text string, ts time.Time) error
	List(ctx context.Context, a, b string, limit, offset int) ([]*DialogMessage, error)
	DialogsForUser(ctx context.Context, user string, limit, offset int) ([]*DialogPreview, error)
	Close() error
}

func newStorage() DialogStorage {
	switch os.Getenv("DIALOG_BACKEND") {
	case "postgres":
		return NewPostgresStorage(os.Getenv("DIALOG_PG_DSN"))
	case "tarantool":
		return NewTarantoolStorage(TarantoolConn{
			Addr: os.Getenv("TARANTOOL_ADDR"), // host:3301
			User: os.Getenv("TARANTOOL_USER"),
			Pass: os.Getenv("TARANTOOL_PASS"),
		})
	default:
		return NewMemoryStorage() // fallback
	}
}

var storage DialogStorage

// middleware
func userContextMiddleware() gin.HandlerFunc {
	return func(c *gin.Context) {
		userId := c.GetHeader("X-User-ID")
		if userId == "" {
			c.JSON(http.StatusUnauthorized, gin.H{"message": "User ID header required"})
			c.Abort()
			return
		}
		c.Set("userId", userId)
		c.Next()
	}
}

// handlers
func sendMessage(c *gin.Context) {
	currentUserId := c.GetString("userId")
	toUserId := c.Param("user_id")

	var req MessageSendRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"message": "Invalid request data"})
		return
	}
	if currentUserId == toUserId {
		c.JSON(http.StatusBadRequest, gin.H{"message": "Cannot send message to yourself"})
		return
	}

	ts := time.Now().UTC()
	if err := storage.Send(c, currentUserId, toUserId, req.Text, ts); err != nil {
		log.Printf("send error: %v", err)
		c.JSON(http.StatusInternalServerError, gin.H{"message": "Store error"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"message": "Message sent successfully"})
}

func getDialog(c *gin.Context) {
	currentUserId := c.GetString("userId")
	otherUserId := c.Param("user_id")

	msgs, err := storage.List(c, currentUserId, otherUserId, 500, 0)
	if err != nil {
		log.Printf("list error: %v", err)
		c.JSON(http.StatusInternalServerError, gin.H{"message": "Store error"})
		return
	}
	c.JSON(http.StatusOK, msgs)
}

func getUserDialogs(c *gin.Context) {
	currentUserId := c.GetString("userId")

	// ?limit, ?offset (по умолчанию 100/0)
	limit := 100
	offset := 0
	if v := c.Query("limit"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= 1000 {
			limit = n
		}
	}
	if v := c.Query("offset"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n >= 0 {
			offset = n
		}
	}

	items, err := storage.DialogsForUser(c, currentUserId, limit, offset)
	if err != nil {
		log.Printf("dialogs error: %v", err)
		c.JSON(http.StatusInternalServerError, gin.H{"message": "Store error"})
		return
	}
	c.JSON(http.StatusOK, items)
}

func health(c *gin.Context) {
	c.JSON(http.StatusOK, gin.H{
		"status":  "ok",
		"service": "dialog-service",
	})
}

func setupRoutes() *gin.Engine {
	r := gin.Default()
	
	r.Use(func(c *gin.Context) {
		c.Writer.Header().Set("Access-Control-Allow-Origin", "*")
		c.Writer.Header().Set("Access-Control-Allow-Credentials", "true")
		c.Writer.Header().Set("Access-Control-Allow-Headers", "Content-Type, Content-Length, Accept-Encoding, X-CSRF-Token, Authorization, accept, origin, Cache-Control, X-Requested-With, X-User-ID")
		c.Writer.Header().Set("Access-Control-Allow-Methods", "POST, OPTIONS, GET, PUT, DELETE")
		if c.Request.Method == "OPTIONS" {
			c.AbortWithStatus(204)
			return
		}
		c.Next()
	})

	r.GET("/health", health)

	protected := r.Group("/")
	protected.Use(userContextMiddleware())
	{
		protected.POST("/dialog/:user_id/send", sendMessage)
		protected.GET("/dialog/:user_id/list", getDialog)
		protected.GET("/dialogs", getUserDialogs)
	}
	return r
}

func main() {
	ctx := context.Background()
	storage = newStorage()
	if err := storage.Init(ctx); err != nil {
		log.Fatalf("storage init: %v", err)
	}
	defer storage.Close()

	port := os.Getenv("PORT")
	if port == "" {
		port = "8081"
	}
	log.Printf("Dialog Service [%s] on :%s", os.Getenv("DIALOG_BACKEND"), port)
	log.Fatal(setupRoutes().Run(":" + port))
}
