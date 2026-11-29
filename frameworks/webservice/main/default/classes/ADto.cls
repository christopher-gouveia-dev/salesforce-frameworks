/**
 * @Description : Base class of the request DTOs sent by AWebservice (serialized with JSON.serialize)
 * @Version : 2.0.0
 * @Commentary : v2.0.0: technical fields are transient, so they are no longer sent in the request body.
 */
public abstract with sharing class ADto {
    public transient String dtoName = 'Undefined';
    public transient String dtoErrorMessage = 'Undefined error';

    /**
     * @Description : Check the DTO before sending it; fill dtoErrorMessage when invalid
     * @return Boolean : true if the DTO can be sent
     */
    public abstract Boolean validate();
}
