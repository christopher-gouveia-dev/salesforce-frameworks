/**
 * @Description : Base class of the mappers used by AWebservice to build the request DTO
 * @Version : 2.0.0
 * @Commentary : v2.0.0: virtual methods, a mapper only overrides the direction it needs.
 */
public virtual with sharing class AMapper {
    /**
     * @Description : Build the request DTO from Salesforce data
     * @return ADto : the DTO to send
     */
    public virtual ADto generateDtoFromSf() {
        return null;
    }

    /**
     * @Description : Build a DTO from a JSON payload (e.g. a response body)
     * @Param payload (String) : JSON payload
     * @return ADto : the DTO
     */
    public virtual ADto generateDtoFromJson(String payload) {
        return null;
    }
}
