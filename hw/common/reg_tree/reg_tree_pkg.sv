// Register Tree Package - Common types and interfaces
package reg_tree_pkg;

    // Request going down the tree
    typedef struct packed {
        logic        valid;
        logic        wr;        // 1=write, 0=read
        logic [7:0]  endpoint;  // target endpoint ID (supports 256 endpoints)
        logic [7:0]  offset;    // register offset within endpoint
        logic [63:0] wdata;     // write data
    } reg_tree_req_t;

    // Response coming back up the tree
    typedef struct packed {
        logic        ack;       // response valid
        logic [63:0] rdata;     // read data
    } reg_tree_resp_t;

endpackage
